import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';

/// Round 35 — the Home "Today Summary" data layer: a content-for-content
/// port of the native implementation.
///
/// Native spec (traced, not assumed):
/// - Subtitle + plan: `TodayViewModel.uiState` combine block
///   (`TodayViewModel.kt`) over medications / reminders / habits /
///   today's dose occurrences / today's completed-reminder set.
/// - Trends: `HealthComparisonRepository.getWhatChangedComparisons`
///   (Sleep Duration, Resting Heart Rate, Symptom Logs — in that
///   order), rendered by `TodayScreen.kt` item 3.
///
/// Where each native source lives in the Flutter/server world:
/// - Medications: the sync pull's `profile.medications` blob — rows of
///   native's view-model `Medication` shape `{id (uuid), name, dose,
///   frequency, startDate, endDate, isPresent, isDeleted, updatedAt}`.
///   The blob carries NO `timesPerDay` (native restores it as 1 on a
///   fresh install), so every med yields the single "Daily" slot —
///   exactly what native shows for the same server data.
/// - Dose status: native occurrences are device-local and never sync
///   (`syncState = "SAVED_LOCALLY"`, no API route). The one synced
///   trace of a dose action is the log entry native writes on TAKEN
///   (`ScheduledDoseRepository.recordDoseAction`: category Medication,
///   body "Took {name} {dose}", and a skip after a take rewrites that
///   body to "[Corrected to Skipped] …"). Round 41 (founder:
///   "everything you check off should be logged" + delete-the-log
///   restores the item): the pulled entries are the dose's source of
///   truth — an uncorrected "Took …" entry reads TAKEN, a corrected
///   one reads SKIPPED, no entry reads PENDING; [TodayPlanStore]
///   keeps the device-local record and remains the only trace of a
///   SNOOZE (native logs nothing for one either).
/// - Reminders: NOT a plan source since the Reminders train
///   (Dec 1, 2026, founder directive: "a reminder is a nudge,
///   never a checklist item"). Reminders are notifications only:
///   they never enter the plan, the remaining/overdue counts, or
///   completion/streak math. (Native and Round 41 treated them
///   as plan items whose check-off posted a "Completed reminder:
///   {title}" entry; entries of that shape already in a user's
///   log are inert history — they prove nothing and count toward
///   nothing — and are never produced by this surface again.)
/// - Habits: `GET /api/habits` supplies the plan rows and completion
///   dates. Check-ins also mirror a "Completed habit: {title}" History entry.
/// - Trends biometrics: Health Connect via [HealthConnectService]
///   (per-day sleep minutes + resting-HR history). Symptom counts
///   come from the pulled entries + categories.
///
/// Data-shape rules enforced here (team history):
/// - Server int8 fields arrive as JSON strings (node-pg): every id /
///   timestamp / hour parse tolerates numeric strings, nums, and
///   garbage (→ skipped row, never a crash, never raw JSON on screen).
/// - Biometric 0 = failed read: sleep/RHR values ≤ 0 are excluded
///   before any averaging, exactly as native filters `> 0`.
/// - Nothing here ever throws: every source degrades to its honest
///   empty outcome, and a failed sync pull falls back to the
///   account-bound, date-bound [TodaySummaryCache].

// ── Shared tolerant parses (Rounds 19–20 pattern) ────────────────────

/// Loose int: num → int, numeric string → int, anything else → null.
int? parseLooseIntOrNull(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

/// Loose bool: bool → itself, num 1/0 → true/false, string
/// 'true'/'false'/'1'/'0' (trimmed, any case) → true/false, anything
/// else (including absent) → null. The sync payload serializes
/// loosely (the same blob carries int8s as strings), so flag checks
/// must never rely on strict `== true` / `== false` identity.
bool? parseLooseBoolOrNull(dynamic v) {
  if (v is bool) return v;
  if (v is num) {
    if (v == 1) return true;
    if (v == 0) return false;
    return null;
  }
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
  }
  return null;
}

String dateStrOf(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// ── Dose status (native `ActionStatus`) ──────────────────────────────

enum DoseStatus { pending, taken, skipped, snoozed }

String doseStatusName(DoseStatus s) => switch (s) {
      DoseStatus.pending => 'PENDING',
      DoseStatus.taken => 'TAKEN',
      DoseStatus.skipped => 'SKIPPED',
      DoseStatus.snoozed => 'SNOOZED',
    };

DoseStatus? doseStatusFromName(String name) => switch (name) {
      'TAKEN' => DoseStatus.taken,
      'SKIPPED' => DoseStatus.skipped,
      'SNOOZED' => DoseStatus.snoozed,
      'PENDING' => DoseStatus.pending,
      _ => null,
    };

// ── Plan items (native `TodayPlanItem`) ──────────────────────────────

enum PlanItemKind { medication, reminder, habit }

class TodayPlanItem {
  final PlanItemKind kind;

  /// Native-style stable id: `med_<key>_<slot>`, `rem_<id>`,
  /// `habit_<id>`.
  final String id;
  final String title;
  final String timeDisplay;
  final bool isCompleted;

  /// Medications only; [DoseStatus.pending] for other kinds.
  final DoseStatus status;

  /// Medications only: the dose line value (may be '').
  final String dose;

  /// Medications only: blob identifier (uuid when present, else name)
  /// + slot label, for plan-store action keys.
  final String medKey;
  final String slot;

  /// Reminders only: native reminder id (blob `id`).
  final int reminderId;
  final int reminderHour;
  final int reminderMinute;

  /// Habits only.
  final String habitId;
  final String habitTargetTime;

  const TodayPlanItem({
    required this.kind,
    required this.id,
    required this.title,
    required this.timeDisplay,
    required this.isCompleted,
    this.status = DoseStatus.pending,
    this.dose = '',
    this.medKey = '',
    this.slot = '',
    this.reminderId = 0,
    this.reminderHour = 0,
    this.reminderMinute = 0,
    this.habitId = '',
    this.habitTargetTime = 'Anytime',
  });

  /// Port of native `TodayPlanItem.isOverdue()` (the per-row badge
  /// rule — distinct from the summary overdue count below).
  bool isOverdue(DateTime now) {
    if (isCompleted) return false;
    // A skipped dose is an intentional action, not a missed one.
    if (kind == PlanItemKind.medication && status == DoseStatus.skipped) {
      return false;
    }
    switch (kind) {
      case PlanItemKind.medication:
        return switch (slot) {
          'Morning' => now.hour >= 12,
          'Evening' => now.hour >= 20,
          'Daily' => now.hour >= 18,
          _ => false,
        };
      case PlanItemKind.reminder:
        return now.hour > reminderHour ||
            (now.hour == reminderHour && now.minute > reminderMinute);
      case PlanItemKind.habit:
        final target = habitTargetTime;
        if (target == 'Anytime') return false;
        final parts = target.split(':');
        if (parts.length != 2) return false;
        final hour = int.tryParse(parts[0]);
        final min = int.tryParse(parts[1]);
        if (hour == null || min == null) return false;
        return now.hour > hour || (now.hour == hour && now.minute > min);
    }
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'id': id,
        'title': title,
        'timeDisplay': timeDisplay,
        'isCompleted': isCompleted,
        'status': doseStatusName(status),
        'dose': dose,
        'medKey': medKey,
        'slot': slot,
        'reminderId': reminderId,
        'reminderHour': reminderHour,
        'reminderMinute': reminderMinute,
        'habitId': habitId,
        'habitTargetTime': habitTargetTime,
      };

  static TodayPlanItem? fromJson(Map<String, dynamic> j) {
    try {
      final kind = PlanItemKind.values
          .where((k) => k.name == j['kind'])
          .firstOrNull;
      if (kind == null) return null;
      return TodayPlanItem(
        kind: kind,
        id: '${j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        timeDisplay: '${j['timeDisplay'] ?? ''}',
        isCompleted: j['isCompleted'] == true,
        status: doseStatusFromName('${j['status'] ?? ''}') ??
            DoseStatus.pending,
        dose: '${j['dose'] ?? ''}',
        medKey: '${j['medKey'] ?? ''}',
        slot: '${j['slot'] ?? ''}',
        reminderId: parseLooseIntOrNull(j['reminderId']) ?? 0,
        reminderHour: parseLooseIntOrNull(j['reminderHour']) ?? 0,
        reminderMinute: parseLooseIntOrNull(j['reminderMinute']) ?? 0,
        habitId: '${j['habitId'] ?? ''}',
        habitTargetTime: '${j['habitTargetTime'] ?? 'Anytime'}',
      );
    } catch (_) {
      return null;
    }
  }
}

// ── Blob row parses ──────────────────────────────────────────────────

/// One medication from the `profile.medications` blob (native
/// view-model `Medication` shape). Null when the row is deleted,
/// not present (archived), or nameless — native's plan only includes
/// `!isArchived && !isDeleted` meds.
class SummaryMedication {
  final String key; // uuid when present, else the name
  final String name;
  final String dose;

  const SummaryMedication(
      {required this.key, required this.name, required this.dose});

  static SummaryMedication? fromBlobRow(Map<String, dynamic> row) {
    try {
      // Tolerant flag parses (founder defect, R35 fix pass): the
      // strict `== true` / `== false` checks this replaces let
      // archived meds through whenever the server serialized the
      // flags as strings/nums, and ignored an explicit `isArchived`
      // stamp entirely. Native ground truth: the profile blob's
      // view-model `Medication` (SettingsViewModel.kt:1684) carries
      // `isPresent`/`isDeleted`; the sync restore converts
      // `isArchived = !isPresent` (SyncManager.kt, pullAllData med
      // merge); Today's plan keeps only `!isArchived && !isDeleted`
      // (TodayViewModel.kt:213).
      if (parseLooseBoolOrNull(row['isDeleted']) == true) return null;
      if (parseLooseBoolOrNull(row['isArchived']) == true) return null;
      final present = parseLooseBoolOrNull(row['isPresent']);
      if (present == false) return null;
      if (present == null) {
        // No usable present flag: fall back to the end-date signal,
        // mirroring the Flutter Medications screen's parse — an
        // ended med (a real end date, not native's "Present"
        // sentinel) is not a current med.
        final end = '${row['endDate'] ?? row['endedDate'] ?? ''}'.trim();
        if (end.isNotEmpty && end.toLowerCase() != 'present') return null;
      }
      final name = '${row['name'] ?? ''}'.trim();
      if (name.isEmpty) return null;
      final uuid = '${row['id'] ?? ''}'.trim();
      return SummaryMedication(
        key: uuid.isNotEmpty ? uuid : name,
        name: name,
        dose: '${row['dose'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }
}

/// One reminder from the `profile.reminders` blob (native `Reminder`
/// entity shape). Defaults mirror the entity (12:00, enabled).
class SummaryReminder {
  final int id;
  final String title;
  final int fixedHour;
  final int fixedMinute;
  final bool isEnabled;

  const SummaryReminder({
    required this.id,
    required this.title,
    required this.fixedHour,
    required this.fixedMinute,
    required this.isEnabled,
  });

  /// [fallbackId] keys rows whose blob id is missing/unparseable so
  /// completion state still tracks per row (native rows always carry
  /// an id; this only guards malformed data).
  static SummaryReminder? fromBlobRow(Map<String, dynamic> row,
      {required int fallbackId}) {
    try {
      return SummaryReminder(
        id: parseLooseIntOrNull(row['id']) ?? fallbackId,
        title: '${row['title'] ?? ''}',
        fixedHour: parseLooseIntOrNull(row['fixedHour']) ?? 12,
        fixedMinute: parseLooseIntOrNull(row['fixedMinute']) ?? 0,
        isEnabled: row['isEnabled'] != false,
      );
    } catch (_) {
      return null;
    }
  }
}

// ── Category resolution ──────────────────────────────────────────────
//
// The sync category DTO carries no slug (native `CategoryDtoModel`),
// so — like the round-21 feeling check-in — categories resolve by
// exact name first, then by the native seeded id when a category
// carries it (`DefaultCategories`: Symptoms id 1, Medication id 8).

String? resolveSummaryCategoryId(
  List<QuickLogCategory> categories, {
  required String name,
  required int fallbackId,
}) {
  for (final c in categories) {
    if (c.name.trim().toLowerCase() == name.toLowerCase()) return c.id;
  }
  for (final c in categories) {
    // GAP-18: category ids are strings now; the seeded fallback
    // ids (Symptoms 1, Medication 8) are legacy numeric ids.
    if (c.id == '$fallbackId') return c.id;
  }
  return null;
}

// ── Plan computation (port of the TodayViewModel combine block) ─────

/// Whether a plan item is RESOLVED for completion counting: it is
/// completed, OR it is a medication dose the user deliberately
/// SKIPPED (founder ruling, Nov 25, 2026 — a skipped Daily Summary
/// item counts as completed everywhere completion is computed:
/// the items-remaining count + subtitle, Daily Summary day
/// completion, streak credit, and the YAY celebration).
///
/// This is the ONE resolved definition for the whole client:
/// [buildTodayPlan] uses it for BOTH the rendered-items filter and
/// `remainingCount`, so the card subtitle, the sheet header, the
/// sheet plan line, the progress bar, and `isSummaryComplete` can
/// never disagree again (the Nov 25 founder screenshots: progress
/// full + "Everything planned for today is complete" beside
/// "1 item remaining" — the rendered list used this rule while the
/// count used taken-only `isCompleted`).
///
/// Per-item records are NOT changed by this predicate: a skipped
/// dose's `isCompleted` stays false (taken-only) and its `status`
/// stays [DoseStatus.skipped], so adherence / medication views
/// still read it as skipped, never taken. A SNOOZED dose is not
/// resolved — it stays remaining and keeps rendering.
///
/// The `vm:never-inline` pragma keeps this function a standalone
/// symbol in the AOT snapshot: its name is the shipped-binary
/// marker for this ruling (verified by `strings` on the built
/// libapp.so) — inlined, the name disappears from the binary even
/// though the logic ships.
@pragma('vm:never-inline')
bool todayPlanItemResolved(TodayPlanItem i) =>
    i.isCompleted ||
    (i.kind == PlanItemKind.medication && i.status == DoseStatus.skipped);

class TodayPlanData {
  /// The RENDERED plan (Round 41 founder rule): completed/resolved
  /// items are excluded entirely — no dimmed or struck-through rows.
  /// Completion shows only in [remainingCount] / [summaryText].
  final List<TodayPlanItem> items;

  /// How many items were planned in total, completed ones included.
  /// Distinguishes "nothing was ever planned" ([plannedCount] 0 →
  /// 'No plans recorded today') from "everything is done"
  /// ([plannedCount] > 0 with an empty [items] → the completed
  /// message) in the card's expanded body.
  final int plannedCount;
  final int remainingCount;
  final int overdueCount;
  final String summaryText;

  /// The resolved (taken, skipped or completed) items, in plan
  /// order. Full-screen Daily Summary (Dec 19, 2026, Tyson): the
  /// "done today" strip names them and the Meds/Habits pills count
  /// them. They are NEVER rendered as plan rows (Round 41 still
  /// holds for the plan list). Empty for pre-Dec-19 cache blobs.
  final List<TodayPlanItem> resolvedItems;

  const TodayPlanData({
    required this.items,
    required this.remainingCount,
    required this.overdueCount,
    required this.summaryText,
    this.plannedCount = 0,
    this.resolvedItems = const [],
  });

  static const empty = TodayPlanData(
    items: [],
    remainingCount: 0,
    overdueCount: 0,
    summaryText: 'No plans recorded today',
  );

  Map<String, dynamic> toJson() => {
        'items': items.map((i) => i.toJson()).toList(),
        'plannedCount': plannedCount,
        'remainingCount': remainingCount,
        'overdueCount': overdueCount,
        'summaryText': summaryText,
        'resolvedItems': resolvedItems.map((i) => i.toJson()).toList(),
      };

  static TodayPlanData? fromJson(Map<String, dynamic> j) {
    try {
      final rawItems = j['items'];
      if (rawItems is! List) return null;
      final items = <TodayPlanItem>[];
      for (final r in rawItems) {
        if (r is Map<String, dynamic>) {
          final item = TodayPlanItem.fromJson(r);
          if (item != null) items.add(item);
        }
      }
      final resolved = <TodayPlanItem>[];
      final rawResolved = j['resolvedItems'];
      if (rawResolved is List) {
        for (final r in rawResolved) {
          if (r is Map<String, dynamic>) {
            final item = TodayPlanItem.fromJson(r);
            if (item != null) resolved.add(item);
          }
        }
      }
      return TodayPlanData(
        resolvedItems: resolved,
        items: items,
        // Pre-R41 cache blobs carry no plannedCount; their items
        // still included completed rows, so the item count is the
        // honest fallback.
        plannedCount: parseLooseIntOrNull(j['plannedCount']) ?? items.length,
        remainingCount: parseLooseIntOrNull(j['remainingCount']) ?? 0,
        overdueCount: parseLooseIntOrNull(j['overdueCount']) ?? 0,
        summaryText: '${j['summaryText'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Whether today's pulled entries prove [medName] was taken: native
/// writes body "Took {name}" / "Took {name} {dose}" into the
/// Medication category on TAKEN, and a later skip rewrites the body
/// with a "[Corrected to Skipped] " prefix — such rows never count.
bool medTakenFromEntries({
  required String medName,
  required List<QuickLogEntry> todayEntries,
  required String? medicationCategoryId,
}) {
  if (medicationCategoryId == null) return false;
  for (final e in todayEntries) {
    if (e.categoryId != medicationCategoryId) continue;
    final body = e.body.trim();
    if (body.startsWith('[Corrected to Skipped]')) continue;
    if (body == 'Took $medName' || body.startsWith('Took $medName ')) {
      return true;
    }
  }
  return false;
}

/// Whether today's pulled entries prove [medName] was SKIPPED: the
/// "[Corrected to Skipped] Took …" body a skip leaves in the
/// Medication category (Round 41: a skip from pending posts that
/// body directly; a skip after a take rewrites the take's entry —
/// either way exactly one such entry stands in the log, and
/// deleting it restores the dose to pending on the next load).
bool medSkippedFromEntries({
  required String medName,
  required List<QuickLogEntry> todayEntries,
  required String? medicationCategoryId,
}) {
  if (medicationCategoryId == null) return false;
  const prefix = '[Corrected to Skipped] Took ';
  for (final e in todayEntries) {
    if (e.categoryId != medicationCategoryId) continue;
    final body = e.body.trim();
    if (!body.startsWith(prefix)) continue;
    final rest = body.substring(prefix.length);
    if (rest == medName || rest.startsWith('$medName ')) return true;
  }
  return false;
}

/// Body of the History entry a habit check-in creates.
String habitCompletionBody(String habitTitle) => 'Completed habit: $habitTitle';

/// Builds the plan: meds (Daily slot) → habits; sorted
/// incomplete first, then by `timeDisplay` string;
/// remaining/overdue counts and the subtitle string follow the
/// native formulas verbatim over the FULL plan. (Native's plan
/// also carried enabled reminders; the Reminders train, Dec 1,
/// 2026, removed them — reminders are notifications only. The
/// [reminders] parameter remains for call-site compatibility
/// and is ignored.)
///
/// Round 41 founder rules layered on the native computation:
/// - The RETURNED `items` exclude every completed/resolved item
///   (taken or skipped meds, completed habits) — completed items
///   never render. Counts and the subtitle still derive from
///   the full plan, so completion shows there and nowhere else.
/// - Habit completion comes from the habit's server logs. Medication
///   completion comes from today's medication entries, so deleting one
///   restores the dose. Snoozed doses keep their local plan-store record.
TodayPlanData buildTodayPlan({
  required List<SummaryMedication> medications,
  required List<SummaryReminder> reminders,
  required List<HabitDto> habits,
  required TodayPlanLocalState localState,
  required List<QuickLogEntry> entries,
  required String? medicationCategoryId,
  String? goalsCategoryId,
  required DateTime now,
}) {
  final todayStr = dateStrOf(now);
  final todayEntries = entries
      .where((e) =>
          dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) ==
          todayStr)
      .toList();

  final plan = <TodayPlanItem>[];

  for (final med in medications) {
    // The profile blob carries no timesPerDay; native restores it as
    // 1, so the slot list is exactly ["Daily"] (native uses
    // ["Morning", "Evening"] only when timesPerDay > 1 locally).
    const slot = 'Daily';
    final explicit =
        localState.medActions[TodayPlanStore.medActionKey(med.key, slot)];
    final status = medTakenFromEntries(
      medName: med.name,
      todayEntries: todayEntries,
      medicationCategoryId: medicationCategoryId,
    )
        ? DoseStatus.taken
        : medSkippedFromEntries(
            medName: med.name,
            todayEntries: todayEntries,
            medicationCategoryId: medicationCategoryId,
          )
            ? DoseStatus.skipped
            : (explicit == DoseStatus.snoozed
                ? DoseStatus.snoozed
                : DoseStatus.pending);
    plan.add(TodayPlanItem(
      kind: PlanItemKind.medication,
      id: 'med_${med.key}_$slot',
      title: med.name,
      timeDisplay: slot,
      isCompleted: status == DoseStatus.taken,
      status: status,
      dose: med.dose,
      medKey: med.key,
      slot: slot,
    ));
  }

  // Reminders train (Dec 1, 2026): [reminders] is accepted for
  // call-site compatibility and deliberately contributes NOTHING
  // — reminders are notifications only, never plan items, and no
  // reminder can enter the counts below or completion/streak
  // math. (The parameter stays so the loader, the feeling-day
  // plan builder, and stored call sites keep their shape; the
  // plan is medications + habits only.)

  for (final habit in habits) {
    plan.add(TodayPlanItem(
      kind: PlanItemKind.habit,
      id: 'habit_${habit.id}',
      title: habit.title,
      timeDisplay: habit.targetTime,
      isCompleted: habit.logs.contains(todayStr),
      habitId: habit.id,
      habitTargetTime: habit.targetTime,
    ));
  }

  plan.sort((a, b) {
    if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
    return a.timeDisplay.compareTo(b.timeDisplay);
  });

  // Founder ruling (Nov 25, 2026): remaining counts UNRESOLVED
  // items under the ONE resolved definition ([todayPlanItemResolved])
  // — a deliberately skipped dose resolves the item here exactly as
  // it does in the rendered-items filter below, so the subtitle,
  // day completion, streak credit, and the celebration all agree
  // with what the user sees rendered.
  final remainingCount =
      plan.where((i) => !todayPlanItemResolved(i)).length;

  // Native's summary overdue count (NOT the per-row badge rule):
  // meds count only a missed Morning slot at/after noon, habits
  // never; resolved items (completed or skipped) exempt.
  // Reminders train (Dec 1, 2026): reminders never enter the
  // plan, so they can never raise this count; the reminder arm
  // below exists only so a stored plan blob's parsed reminder
  // item (kept for JSON compatibility) counts as never overdue.
  final overdueCount = plan.where((item) {
    if (todayPlanItemResolved(item)) return false;
    return switch (item.kind) {
      PlanItemKind.medication =>
        item.slot == 'Morning' && now.hour >= 12,
      PlanItemKind.reminder => false,
      PlanItemKind.habit => false,
    };
  }).length;

  final summaryText = remainingCount > 0
      ? '$remainingCount item${remainingCount > 1 ? 's' : ''} remaining'
          '${overdueCount > 0 ? ' · $overdueCount overdue' : ''}'
      : (plan.isNotEmpty
          ? 'Everything planned for today is complete'
          : 'No plans recorded today');

  // Round 41 rendering rule: completed/resolved items do not
  // render at all. A skipped dose is resolved (an intentional
  // action, never an open task), so it leaves the rendered plan
  // alongside taken doses and completed habits. The
  // filter uses the SAME top-level predicate as the counts above
  // ([todayPlanItemResolved]) — one definition, by construction.
  return TodayPlanData(
    items: plan.where((i) => !todayPlanItemResolved(i)).toList(),
    resolvedItems: plan.where(todayPlanItemResolved).toList(),
    plannedCount: plan.length,
    remainingCount: remainingCount,
    overdueCount: overdueCount,
    summaryText: summaryText,
  );
}

// ── Trends (port of HealthComparisonRepository) ─────────────────────

class TrendComparison {
  final String metricName;
  final String currentPeriod;
  final String comparisonPeriod;
  final String differenceText;
  final String dataSource;
  final String lastUpdatedTime;

  const TrendComparison({
    required this.metricName,
    required this.currentPeriod,
    required this.comparisonPeriod,
    required this.differenceText,
    required this.dataSource,
    required this.lastUpdatedTime,
  });

  Map<String, dynamic> toJson() => {
        'metricName': metricName,
        'currentPeriod': currentPeriod,
        'comparisonPeriod': comparisonPeriod,
        'differenceText': differenceText,
        'dataSource': dataSource,
        'lastUpdatedTime': lastUpdatedTime,
      };

  static TrendComparison? fromJson(Map<String, dynamic> j) {
    try {
      return TrendComparison(
        metricName: '${j['metricName'] ?? ''}',
        currentPeriod: '${j['currentPeriod'] ?? ''}',
        comparisonPeriod: '${j['comparisonPeriod'] ?? ''}',
        differenceText: '${j['differenceText'] ?? ''}',
        dataSource: '${j['dataSource'] ?? ''}',
        lastUpdatedTime: '${j['lastUpdatedTime'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Port of native's symptom-log counting: entries in
/// [today − 7d at local midnight, now], matched by the Symptoms
/// category id, or — native's legacy fallback — categoryId 0 entries
/// whose body names headache/nausea/fatigue.
int countSymptomLogs({
  required List<QuickLogEntry> entries,
  required String? symptomsCategoryId,
  required DateTime now,
}) {
  final today = DateTime(now.year, now.month, now.day);
  // Calendar −7 days (A1): an elapsed step from midnight lands at
  // 01:00 / 23:00 across a DST change, moving the edge by 1 h.
  final startMs =
      DateTime(today.year, today.month, today.day - 7).millisecondsSinceEpoch;
  final nowMs = now.millisecondsSinceEpoch;
  var count = 0;
  for (final e in entries) {
    if (e.timestamp < startMs || e.timestamp > nowMs) continue;
    final matchesCategory =
        symptomsCategoryId != null && e.categoryId == symptomsCategoryId;
    final body = e.body.toLowerCase();
    final matchesLegacy = e.categoryId == '0' &&
        (body.contains('headache') ||
            body.contains('nausea') ||
            body.contains('fatigue'));
    if (matchesCategory || matchesLegacy) count++;
  }
  return count;
}

/// Builds the comparison list in native's order (Sleep, Resting
/// Heart Rate, Symptom Logs), each section fail-safe and independent.
/// Biometric maps carry only usable values — callers drop ≤ 0 first
/// (the loader does); the ≥ 3 previous days rule is native's.
List<TrendComparison> buildTrendComparisons({
  required Map<String, int> sleepMinutesByDate,
  required Map<String, int> restingHrByDate,
  required int symptomLogCount,
  required String todayStr,
}) {
  final out = <TrendComparison>[];

  // 1. Sleep Duration.
  final todaySleep = sleepMinutesByDate[todayStr];
  final prevSleep = sleepMinutesByDate.entries
      .where((e) => e.key != todayStr && e.value > 0)
      .map((e) => e.value)
      .toList();
  if (todaySleep != null && todaySleep > 0 && prevSleep.length >= 3) {
    final avgSleep = prevSleep.reduce((a, b) => a + b) / prevSleep.length;
    final diffMins = (todaySleep - avgSleep).toInt();
    final diffText = diffMins < -15
        ? '${diffMins.abs()} minutes shorter than your seven-day average.'
        : diffMins > 15
            ? '$diffMins minutes longer than your seven-day average.'
            : 'Close to your seven-day average.';
    out.add(TrendComparison(
      metricName: 'Sleep Duration',
      // R61 — compact sleep format via the single shared formatter
      // (founder ruling, Oct 15, 2026: `7h6m` everywhere).
      currentPeriod: '${formatSleepMinutes(todaySleep)} today',
      comparisonPeriod:
          '7-day avg (${formatSleepMinutes(avgSleep.toInt())})',
      differenceText: 'Sleep was $diffText',
      dataSource: 'Health Connect',
      lastUpdatedTime: 'Today',
    ));
  }

  // 2. Resting Heart Rate.
  final todayRhr = restingHrByDate[todayStr];
  final prevRhr = restingHrByDate.entries
      .where((e) => e.key != todayStr && e.value > 0)
      .map((e) => e.value)
      .toList();
  if (todayRhr != null && todayRhr > 0 && prevRhr.length >= 3) {
    final avgRhr =
        (prevRhr.reduce((a, b) => a + b) / prevRhr.length).toInt();
    final diffBpm = todayRhr - avgRhr;
    final diffText = diffBpm > 5
        ? '$diffBpm bpm higher than your seven-day average.'
        : diffBpm < -5
            ? '${diffBpm.abs()} bpm lower than your seven-day average.'
            : 'close to your recent average.';
    out.add(TrendComparison(
      metricName: 'Resting Heart Rate',
      currentPeriod: '$todayRhr bpm today',
      comparisonPeriod: '7-day avg ($avgRhr bpm)',
      differenceText: 'Resting heart rate is $diffText',
      dataSource: 'Health Connect',
      lastUpdatedTime: 'Today',
    ));
  }

  // 3. Symptom Logs.
  if (symptomLogCount > 0) {
    out.add(TrendComparison(
      metricName: 'Symptom Logs',
      currentPeriod: '$symptomLogCount logged in past 7 days',
      comparisonPeriod: 'Previous week',
      differenceText:
          'Symptoms were logged $symptomLogCount time${symptomLogCount > 1 ? 's' : ''} this week.',
      dataSource: 'Personal Log Entries',
      lastUpdatedTime: 'Today',
    ));
  }

  return out;
}

// ── Last-known cache (account-bound, date-bound) ─────────────────────

/// The completed summary (plan + trends) from the last successful
/// load, persisted like [HomeDataCache]: memory + one secure-storage
/// JSON blob stamped with the owner email and the device-local date.
/// A different account, a different day, or an unowned blob drops it —
/// a summary is one account's health picture for one day, and neither
/// half may leak across. Used only when a fresh load fails (offline /
/// sync pull down), so Home never shows an error or a blank section
/// for data it showed minutes ago.
class TodaySummaryCache {
  static const String storageKey = 'today_summary_cache_v1';

  static final TodaySummaryCache instance = TodaySummaryCache._internal();
  TodaySummaryCache._internal();

  factory TodaySummaryCache.testInstance() = TodaySummaryCache._internal;

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
  }

  String? _ownerEmail;
  String? _date;
  TodayPlanData? _plan;
  List<TrendComparison>? _trends;

  @visibleForTesting
  void debugReset() {
    _ownerEmail = null;
    _date = null;
    _plan = null;
    _trends = null;
  }

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Drops [PlanItemKind.reminder] items from a cached plan as it
  /// is materialized for the card (Reminders-train delta, Dec 1,
  /// 2026): a blob written by a pre-upgrade build can still carry
  /// reminder rows, and the card must NEVER render or toggle
  /// them. This is a cache-load strip ONLY —
  /// [TodayPlanData.fromJson] parse compatibility is untouched
  /// (the blob still parses with its reminder items intact).
  static TodayPlanData _withoutReminderItems(TodayPlanData plan) {
    if (!plan.items.any((i) => i.kind == PlanItemKind.reminder)) {
      return plan;
    }
    return TodayPlanData(
      items: [
        for (final i in plan.items)
          if (i.kind != PlanItemKind.reminder) i,
      ],
      resolvedItems: [
        for (final i in plan.resolvedItems)
          if (i.kind != PlanItemKind.reminder) i,
      ],
      plannedCount: plan.plannedCount,
      remainingCount: plan.remainingCount,
      overdueCount: plan.overdueCount,
      summaryText: plan.summaryText,
    );
  }

  /// Synchronous snapshot for the card's first frame. Null unless the
  /// in-memory copy belongs to [email] and [todayStr].
  ({TodayPlanData plan, List<TrendComparison> trends})? snapshot({
    required String? email,
    required String todayStr,
  }) {
    if (_plan == null || _trends == null) return null;
    if (_date != todayStr) return null;
    final expected = _normalizeEmail(email);
    if (expected != null && _ownerEmail != expected) return null;
    if (expected == null && _ownerEmail != null) return null;
    return (plan: _withoutReminderItems(_plan!), trends: _trends!);
  }

  /// Stores a completed load in memory and persists it. Never throws.
  ///
  /// A save under an unreadable (null) session email is dropped
  /// entirely when the cache already belongs to a known account:
  /// writing would re-stamp the blob `ownerEmail: null`, erasing its
  /// ownership record (Vera R35 re-review BLOCKING 1 — the same rule
  /// [load] and [snapshot] enforce on the read side).
  Future<void> save({
    required String? email,
    required String todayStr,
    required TodayPlanData plan,
    required List<TrendComparison> trends,
  }) async {
    final normalized = _normalizeEmail(email);
    if (normalized == null && await _hasKnownOwner()) return;
    _ownerEmail = normalized;
    _date = todayStr;
    _plan = plan;
    _trends = trends;
    try {
      await _write(
        storageKey,
        jsonEncode({
          'ownerEmail': _ownerEmail,
          'date': todayStr,
          'plan': plan.toJson(),
          'trends': trends.map((t) => t.toJson()).toList(),
        }),
      );
    } catch (_) {
      // Memory copy stays; disk simply misses this refresh.
    }
  }

  /// Loads the persisted copy for [email]/[todayStr]; warms memory on
  /// success. Null on missing/corrupt/foreign/stale. A blob owned by
  /// a DIFFERENT known account is wiped so it cannot resurface; but
  /// when [email] itself is unreadable (null) and the blob HAS an
  /// owner, the load returns null WITHOUT serving, warming, or
  /// wiping — the owner may be this same account behind a transient
  /// session-read failure (Vera R35 re-review BLOCKING 1, parity
  /// with [snapshot]).
  Future<({TodayPlanData plan, List<TrendComparison> trends})?> load({
    required String? email,
    required String todayStr,
  }) async {
    final mem = snapshot(email: email, todayStr: todayStr);
    if (mem != null) return mem;
    try {
      final raw = await _read(storageKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final blobOwner = decoded['ownerEmail'] is String
          ? _normalizeEmail(decoded['ownerEmail'] as String)
          : null;
      final expected = _normalizeEmail(email);
      if (expected != null && blobOwner != expected) {
        await _wipeDisk();
        return null;
      }
      if (expected == null && blobOwner != null) return null;
      if (decoded['date'] != todayStr) return null;
      final planRaw = decoded['plan'];
      if (planRaw is! Map<String, dynamic>) return null;
      final parsedPlan = TodayPlanData.fromJson(planRaw);
      if (parsedPlan == null) return null;
      // Cache-load strip (see [_withoutReminderItems]): a
      // pre-upgrade blob's reminder rows never reach the card.
      final plan = _withoutReminderItems(parsedPlan);
      final trends = <TrendComparison>[];
      final rawTrends = decoded['trends'];
      if (rawTrends is List) {
        for (final r in rawTrends) {
          if (r is Map<String, dynamic>) {
            final t = TrendComparison.fromJson(r);
            if (t != null) trends.add(t);
          }
        }
      }
      _ownerEmail = blobOwner;
      _date = todayStr;
      _plan = plan;
      _trends = trends;
      return (plan: plan, trends: trends);
    } catch (_) {
      return null;
    }
  }

  /// Pre-frame warm (Home First-Paint package, Nov 24, 2026):
  /// populate the in-memory copy from the disk blob before
  /// `runApp`, mirroring [HomeDataCache.warmFromDisk]'s place in
  /// main.dart's warm list, so the card's `_seedFromCache`
  /// (memory-only `snapshot`) hits on a cold start and the card
  /// paints the last-known plan on its first frame instead of
  /// waiting on the sync-pull chain.
  ///
  /// Account binding: the disk blob DOES carry ownership — [save]
  /// stamps `ownerEmail` into it — so the warm delegates to [load],
  /// which enforces exactly the [clearIfOwnerMismatch] discipline
  /// on the read side: a blob owned by a DIFFERENT known account
  /// than [currentEmail] is wiped and never warmed; when
  /// [currentEmail] is unreadable (null) and the blob HAS an owner,
  /// nothing is warmed and nothing is wiped (the owner may be this
  /// same account behind a transient session-read failure). A
  /// stale-date blob warms nothing. Never throws ([load] is
  /// fail-safe).
  Future<void> warmFromDisk({
    String? currentEmail,
    String? todayStr,
  }) async {
    await load(
      email: currentEmail,
      todayStr: todayStr ?? dateStrOf(DateTime.now()),
    );
  }

  Future<void> _wipeDisk() async {
    try {
      await _delete(storageKey);
    } catch (_) {}
  }

  /// True when this cache already belongs to a known account — in
  /// memory, or (cold start, memory not yet warmed) stamped on the
  /// disk blob. Best-effort: a read failure reads as "no known
  /// owner", matching the load path's degrade-to-empty rule.
  Future<bool> _hasKnownOwner() async {
    if (_ownerEmail != null) return true;
    try {
      final raw = await _read(storageKey);
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      final owner = decoded['ownerEmail'];
      return owner is String && _normalizeEmail(owner) != null;
    } catch (_) {
      return false;
    }
  }

  /// Wipes memory + disk (logout hook). Never throws.
  Future<void> clear() async {
    debugReset();
    await _wipeDisk();
  }

  /// Login/register-success ownership enforcement (R19c pattern,
  /// parity with [HomeDataCache.clearIfOwnerMismatch]): when the
  /// cached summary belongs to a different account than [email], it
  /// is wiped and the new account is bound in its place. A matching
  /// owner keeps everything — a same-account re-login must not
  /// destroy the last-known summary the offline fallback depends
  /// on. An unreadable (null) [email] enforces nothing. Never
  /// throws; returns true when a wipe happened.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    if (_ownerEmail == expected) return false;
    if (_ownerEmail != null || _plan != null) {
      await clear();
      _ownerEmail = expected;
      return true;
    }
    // Memory is cold: the disk blob may still be a previous
    // account's (cold start straight into a different account's
    // login), so ownership is decided by the blob's stamp.
    var wiped = false;
    try {
      final raw = await _read(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final owner = decoded['ownerEmail'];
          final blobOwner =
              owner is String ? _normalizeEmail(owner) : null;
          if (blobOwner != expected) {
            // Foreign — or unowned-but-populated, which the R19c
            // pattern treats as untrusted once an account is known.
            await _wipeDisk();
            wiped = true;
          }
        }
      }
    } catch (_) {}
    _ownerEmail = expected;
    return wiped;
  }
}

// ── Loader / actions ─────────────────────────────────────────────────

class TodaySummaryData {
  final TodayPlanData plan;
  final List<TrendComparison> trends;

  /// True when this came from [TodaySummaryCache] because the fresh
  /// load failed — the values are last-known, not live.
  final bool fromCache;

  /// True when the sync pull succeeded (plan sources are live).
  final bool pullSucceeded;
  /// False means the plan could not be read, not an empty or completed day.
  final bool planKnown;

  const TodaySummaryData({
    required this.plan,
    required this.trends,
    this.fromCache = false,
    this.pullSucceeded = false,
    this.planKnown = true,
  });
}

/// Orchestrates one summary load + the plan-row actions. Every method
/// is fail-safe (never throws): the card renders honest empty states
/// on failure, and last-known values whenever the cache has them.
class TodaySummaryLoader {
  final TabsBackend backend;
  final HealthConnectService hc;
  final TodayPlanStore planStore;
  final TodaySummaryCache cache;
  final SessionStore sessionStore;

  /// The reminder scheduling surface for the habit-completion
  /// re-projection (see [setHabitCompleted]). Null (standalone
  /// mounts, most tests) = no re-projection — the pre-fix
  /// behaviour of this path; Home passes its app-level service
  /// through [TodaySummaryCard], which is what wires production.
  final ReminderNotificationService? notificationService;

  /// R70 WS2 — the local-first union reader (store ∪ fresh HC).
  final HealthHistoryQueries historyQueries;

  /// Offline-streak package: check-ins made with no connection.
  final HabitLogOutbox outbox;

  /// Offline-streak package: the last answered pull + habits.
  final OfflineSyncSnapshot offlineSnapshot;

  TodaySummaryLoader({
    TabsBackend? backend,
    HealthConnectService? hc,
    TodayPlanStore? planStore,
    TodaySummaryCache? cache,
    SessionStore? sessionStore,
    HealthHistoryQueries? historyQueries,
    ReminderNotificationService? notificationService,
    HabitLogOutbox? outbox,
    OfflineSyncSnapshot? offlineSnapshot,
  }) : this._internal(
          backend ?? TabsBackend(),
          hc ?? HealthConnectService(),
          planStore ?? TodayPlanStore.instance,
          cache ?? TodaySummaryCache.instance,
          sessionStore ?? SessionStore(),
          historyQueries,
          notificationService,
          outbox ?? HabitLogOutbox.instance,
          offlineSnapshot ?? OfflineSyncSnapshot.instance,
        );

  TodaySummaryLoader._internal(
    this.backend,
    this.hc,
    this.planStore,
    this.cache,
    this.sessionStore,
    HealthHistoryQueries? queries,
    this.notificationService,
    this.outbox,
    this.offlineSnapshot,
  ) : historyQueries = queries ?? HealthHistoryQueries(hc: hc);

  Future<String?> _email() async {
    try {
      return await sessionStore.readEmail();
    } catch (_) {
      return null;
    }
  }

  /// The most recent plan this loader computed — the trends phase
  /// re-saves the cache with plan + fresh trends together.
  TodayPlanData? _lastPlan;

  ({String owner, int generation, String day, String category,
      List<QuickLogEntry> entries})? _medicationContext;

  void _rememberMedicationContext(String? email, String day,
      String? category, List<QuickLogEntry> entries,
      ({String owner, int generation})? origin) {
    final owner = LogEntryOutbox.normalizeEmail(email);
    if (owner == null || category == null || origin == null ||
        origin.owner != owner) {
      return;
    }
    _medicationContext = (
      owner: owner, generation: origin.generation, day: day,
      category: category, entries: entries,
    );
  }

  Future<TodayPlanData> _withQueuedMedicationLogs(
    TodayPlanData plan, String? email, DateTime at, String category,
  ) async {
    final entries = await LogEntryOutbox.instance.durableEntriesForOwner(email);
    if (entries.isEmpty) return plan;
    final day = dateStrOf(at);
    final pending = entries.where((entry) =>
        entry.categoryId == category &&
        dateStrOf(DateTime.fromMillisecondsSinceEpoch(entry.timestamp)) == day);
    final bodies = {for (final entry in pending) entry.body.trim()};
    final open = <TodayPlanItem>[];
    final done = <TodayPlanItem>[...plan.resolvedItems];
    var overdue = plan.overdueCount;
    for (final item in plan.items) {
      final body = _medicationLogBody(item);
      final status = item.kind == PlanItemKind.medication
          ? bodies.contains(body)
              ? DoseStatus.taken
              : bodies.contains('[Corrected to Skipped] $body')
                  ? DoseStatus.skipped
                  : null
          : null;
      if (status == null) {
        open.add(item);
      } else {
        if (item.slot == 'Morning' && at.hour >= 12 && overdue > 0) {
          overdue--;
        }
        done.add(TodayPlanItem(
          kind: item.kind, id: item.id, title: item.title,
          timeDisplay: item.timeDisplay, isCompleted: status == DoseStatus.taken,
          status: status, dose: item.dose, medKey: item.medKey, slot: item.slot,
        ));
      }
    }
    if (open.length == plan.items.length) return plan;
    final remaining = open.length;
    return TodayPlanData(
      items: open, resolvedItems: done, plannedCount: plan.plannedCount,
      remainingCount: remaining, overdueCount: overdue,
      summaryText: remaining == 0
          ? 'Everything planned for today is complete'
          : '$remaining item${remaining > 1 ? 's' : ''} remaining'
              '${overdue > 0 ? ' · $overdue overdue' : ''}',
    );
  }

  static String _medicationLogBody(TodayPlanItem item) {
    final dose = item.dose.trim();
    return 'Took ${item.title}${dose.isEmpty ? '' : ' $dose'}';
  }

  /// Daily Summary race (Nov 20, 2026) — serializes the entry-write
  /// critical section (fetch snapshot → allocate id → post) across
  /// ALL of this loader's actions. The card serializes its own
  /// taps, but the loader is the shared write path: two actions
  /// overlapping here (rapid completions the card chain has not
  /// sequenced, a med action racing a habit check-off) each
  /// computed maxId + 1 from the same pulled snapshot and allocated
  /// the SAME entry id, so the second POST upserted over the
  /// first's server row and the first completion was destroyed.
  /// One shared chain for [_postCompletionEntry] and the med
  /// entry delivery means two allocations can never interleave.
  /// The streak settled-state pipeline remains the single writer
  /// for streak state; this chain guards only the entry writes.
  Future<void> _entryWriteChain = Future<void>.value();

  /// Orders the reminder re-projections of overlapping check-ins.
  Future<void> _reminderResyncChain = Future<void>.value();

  /// Runs [section] after every previously queued entry write has
  /// fully landed, in call order. The section's own result/error
  /// flows back to its caller; the chain itself never wedges on a
  /// failed section.
  Future<T> _runEntryWrite<T>(Future<T> Function() section) {
    final result = _entryWriteChain.then((_) => section());
    _entryWriteChain = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Plan-phase load: subtitle + plan items from the sync pull (+
  /// local plan state), WITHOUT touching Health Connect. Native's
  /// plan and trends are independent flows (the plan combine never
  /// waits on `loadHealthComparisons`), and the split matters: the
  /// subtitle and plan render the moment the pull lands instead of
  /// waiting on a dozen bridge reads.
  ///
  /// Trends in the result are the last-known ones from the cache
  /// (or empty on first run); the card follows with [loadLiveTrends]
  /// to swap in the live comparisons.
  ///
  /// On pull failure the plan falls back to the account/date-bound
  /// cache — never an error, never a blank section.
  Future<TodaySummaryData> loadPlan({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final todayStr = dateStrOf(at);
    final email = await _email();
    final origin = await _captureMedSession();
    try {
      final profile = await backend.fetchProfile();
      if (profile != null) {
        // Round 60 — the four reads behind the profile are
        // independent (entries/categories resolve through the pull
        // this loader just cached; habits is its own endpoint; the
        // plan store is a local read), so they run in PARALLEL
        // instead of four sequential awaits.
        final reads = await Future.wait<Object?>([
          backend.fetchLogEntryDtos(),
          backend.fetchLogCategories(),
          backend.fetchHabitsOrNull(),
          planStore.load(email: email, todayStr: todayStr),
        ]);
        final entries = reads[0] as List<QuickLogEntry>;
        final categories = reads[1] as List<QuickLogCategory>;
        // Offline-streak package: check-ins still waiting in the
        // habit outbox read as made.
        final pulledHabits = reads[2] as List<HabitDto>?;
        // A failed habits endpoint is not an empty roster. Fall back to
        // the last confirmed plan instead of showing a false All done.
        if (pulledHabits == null) throw StateError('Habits unavailable');
        final habits = outbox.hasPending
            ? await outbox.overlay(pulledHabits, owner: email)
            : pulledHabits;
        final localState = reads[3] as TodayPlanLocalState;
        final medCategoryId = resolveSummaryCategoryId(categories,
            name: 'Medication', fallbackId: 8);
        final confirmedPlan = buildTodayPlan(
          medications: _parseMeds(profile),
          reminders: _parseReminders(profile),
          habits: habits,
          localState: localState,
          entries: entries,
          medicationCategoryId: medCategoryId,
          now: at,
        );
        _rememberMedicationContext(email, todayStr, medCategoryId, entries,
            origin);
        final plan = await _withQueuedMedicationLogs(
            confirmedPlan, email, at, medCategoryId ?? '8');
        _lastPlan = confirmedPlan;
        final cached =
            await cache.load(email: email, todayStr: todayStr);
        final knownTrends = cached?.trends ?? const <TrendComparison>[];
        unawaited(cache.save(
            email: email,
            todayStr: todayStr,
            plan: confirmedPlan,
            trends: knownTrends));
        return TodaySummaryData(
            plan: plan, trends: knownTrends, pullSucceeded: true);
      }
    } catch (_) {
      // Fall through to the cache path — a summary load failure must
      // never surface as an error or a blank section.
    }
    final cached = await loadCachedPlan(now: at);
    if (cached != null) _lastPlan = cached.plan;
    return cached ?? const TodaySummaryData(
        plan: TodayPlanData.empty, trends: <TrendComparison>[], planKnown: false);
  }

  /// Fast local first paint, also used when the fresh read cannot answer.
  /// A plan reconstructed from the last confirmed roster includes queued
  /// offline check-ins and local medication actions, even on a new day.
  Future<TodaySummaryData?> loadCachedPlan({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final todayStr = dateStrOf(at);
    final email = await _email();
    final offline =
        offlineSnapshot.isEnabled ? await _offlinePlan(at, email) : null;
    if (offline != null) {
      final cachedTrends =
          (await cache.load(email: email, todayStr: todayStr))?.trends;
      return TodaySummaryData(
          plan: offline,
          trends: cachedTrends ?? const <TrendComparison>[],
          fromCache: true);
    }
    final cached = await cache.load(email: email, todayStr: todayStr);
    if (cached != null) {
      final context = _medicationContext;
      final category = context?.owner == LogEntryOutbox.normalizeEmail(email)
          ? context?.category
          : null;
      return TodaySummaryData(
          plan: await _withQueuedMedicationLogs(
            cached.plan, email, at, category ?? '8'),
          trends: cached.trends, fromCache: true);
    }
    return null;
  }

  /// Trends phase: live comparisons from Health Connect + the pulled
  /// entries (reached through this loader's backend, whose in-memory
  /// pull cache makes the re-read cheap). Persists plan + trends to
  /// the last-known cache when a plan is known. Never throws.
  Future<List<TrendComparison>> loadLiveTrends({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final todayStr = dateStrOf(at);
    List<TrendComparison> trends;
    try {
      final pull = await backend.fetchSyncPull();
      if (pull == null) {
        trends = await loadTrends(entries: null, categories: null, now: at);
      } else {
        final entries = await backend.fetchLogEntryDtos();
        final categories = await backend.fetchLogCategories();
        trends =
            await loadTrends(entries: entries, categories: categories, now: at);
      }
    } catch (_) {
      trends = const [];
    }
    final plan = _lastPlan;
    if (plan != null && trends.isNotEmpty) {
      final email = await _email();
      unawaited(cache.save(
          email: email, todayStr: todayStr, plan: plan, trends: trends));
    }
    return trends;
  }

  /// Full load (plan phase + trends phase) — the one-shot API the
  /// loader's own tests exercise; the card uses the two phases
  /// separately so the plan never waits on Health Connect.
  Future<TodaySummaryData> load({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final planData = await loadPlan(now: at);
    final trends = await loadLiveTrends(now: at);
    return TodaySummaryData(
      plan: planData.plan,
      trends: trends.isNotEmpty ? trends : planData.trends,
      fromCache: planData.fromCache,
      pullSucceeded: planData.pullSucceeded,
    );
  }

  /// Today's plan from [offlineSnapshot] (offline-streak package),
  /// or null when no complete snapshot exists for this account.
  Future<TodayPlanData?> _offlinePlan(DateTime at, String? email) async {
    final origin = await _captureMedSession();
    try {
      final profile = await offlineSnapshot.profile(owner: email);
      final rawHabits = await offlineSnapshot.habits(owner: email);
      if (profile == null || rawHabits == null) return null;
      final habits = await outbox.overlay(rawHabits, owner: email);
      final categories =
          await offlineSnapshot.categories(owner: email) ?? const [];
      final saved = await offlineSnapshot.entries(owner: email);
      if (saved == null) return null;
      final entries = await LogEntryOutbox.instance
          .mergeDurablyForOwner(saved, email);
      final category = resolveSummaryCategoryId(categories,
          name: 'Medication', fallbackId: 8);
      _rememberMedicationContext(email, dateStrOf(at), category, saved, origin);
      final localState =
          await planStore.load(email: email, todayStr: dateStrOf(at));
      return buildTodayPlan(
        medications: _parseMeds(profile),
        reminders: _parseReminders(profile),
        habits: habits,
        localState: localState,
        entries: entries,
        medicationCategoryId: category,
        now: at,
      );
    } catch (_) {
      return null;
    }
  }

  /// Delivers queued offline check-ins (offline-streak package):
  /// each lands on its own day, and its History row carries the
  /// moment it was tapped. Returns the number delivered. Never
  /// throws.
  Future<int> flushOfflineHabitLogs({bool Function()? mayContinue}) async {
    try {
      return await outbox.flush(
        backend,
        owner: await _email(),
        mayContinue: mayContinue,
        mirror: (log) async {
          if (log.completed) {
            await postHabitCompletionEntry(log.title, now: log.at);
          } else {
            await deleteHabitCompletionEntry(log.title, now: log.at);
          }
        },
      );
    } catch (_) {
      return 0;
    }
  }

  List<SummaryMedication> _parseMeds(Map<String, dynamic> profile) {
    final out = <SummaryMedication>[];
    for (final row in TabsBackend.decodeProfileList(profile['medications'])) {
      final med = SummaryMedication.fromBlobRow(row);
      if (med != null) out.add(med);
    }
    return out;
  }

  List<SummaryReminder> _parseReminders(Map<String, dynamic> profile) {
    final rows = TabsBackend.decodeProfileList(profile['reminders']);
    final out = <SummaryReminder>[];
    for (var i = 0; i < rows.length; i++) {
      final rem =
          SummaryReminder.fromBlobRow(rows[i], fallbackId: -(i + 1));
      if (rem != null) out.add(rem);
    }
    return out;
  }

  /// Trends only (the card's refresh button — native
  /// `loadHealthComparisons`). [entries]/[categories] null → the
  /// symptom section is skipped (no pulled data to count from).
  Future<List<TrendComparison>> loadTrends({
    required List<QuickLogEntry>? entries,
    required List<QuickLogCategory>? categories,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final todayStr = dateStrOf(at);
    var sleepByDate = <String, int>{};
    var rhrByDate = <String, int>{};
    try {
      // R70 WS2 — one local-first union load for both trend
      // biometrics: the store ∪ fresh HC over the same 9-day
      // window the per-day reads used to cover (today + 8 back,
      // sessions attributed to their end date, as the bridge
      // does). The union's maps are already zero-filtered
      // (biometric 0 = failed read — excluded, never averaged),
      // and this phase still never gates the plan (the card loads
      // the plan first, exactly like native's separate flows).
      final union = await historyQueries.loadDays(
        9,
        end: at,
        metrics: {HistoryMetric.sleep, HistoryMetric.restingHr},
      );
      sleepByDate = union.sleepMinutes;
      rhrByDate = union.restingHr;
    } catch (_) {
      // Section fails safe — other comparisons still build.
    }
    var symptomCount = 0;
    if (entries != null && categories != null) {
      final symptomsId = resolveSummaryCategoryId(categories,
          name: 'Symptoms', fallbackId: 1);
      symptomCount = countSymptomLogs(
          entries: entries, symptomsCategoryId: symptomsId, now: at);
    }
    return buildTrendComparisons(
      sleepMinutesByDate: sleepByDate,
      restingHrByDate: rhrByDate,
      symptomLogCount: symptomCount,
      todayStr: todayStr,
    );
  }

  /// Re-runs trends against a FRESH pull (refresh button): native
  /// re-reads its local stores; Flutter's equivalent is dropping the
  /// in-memory pull cache and re-reading entries/categories.
  Future<List<TrendComparison>> refreshTrends({DateTime? now}) async {
    try {
      backend.invalidateSyncPull();
      final pull = await backend.fetchSyncPull();
      if (pull == null) {
        return await loadTrends(entries: null, categories: null, now: now);
      }
      final entries = await backend.fetchLogEntryDtos();
      final categories = await backend.fetchLogCategories();
      return await loadTrends(
          entries: entries, categories: categories, now: now);
    } catch (_) {
      return await loadTrends(entries: null, categories: null, now: now);
    }
  }

  // ── Plan-row actions (native TodayViewModel handlers) ─────────────

  /// Posts one Round 41 completion entry ([body]) into the
  /// "Goals & Habits" category through the entries write path
  /// (`POST /api/sync/entries`, fresh id = a random v4 UUID since
  /// GAP-18; previously max + 1). Idempotent per body: an entry
  /// that already stands is not duplicated. False when the category
  /// cannot be resolved or the post fails — the caller then treats
  /// the check-off as NOT landed (no phantom completion).
  Future<bool> _postCompletionEntry(String body, DateTime at) async =>
      await _runEntryWrite(
          () => _postCompletionEntryLocked(body, at, detailed: false)) ==
      HabitWriteOutcome.success;

  /// The body of [_postCompletionEntry], run inside
  /// [_runEntryWrite]'s serialized section: its fetch → allocate →
  /// post can never interleave with another entry write.
  ///
  /// Package B: [detailed] routes the post through
  /// [TabsBackend.postLogEntriesDetailed] so the Habits screen can
  /// tell a server refusal from a no-answer failure. With
  /// [detailed] false (Daily Summary) the bool
  /// [TabsBackend.postLogEntries] runs exactly as before and a
  /// failure maps to [HabitWriteOutcome.noAnswer]; its callers read
  /// only success/failure. An unresolvable category is a local
  /// outcome, not a server answer: [HabitWriteOutcome.noAnswer].
  Future<HabitWriteOutcome> _postCompletionEntryLocked(
      String body, DateTime at,
      {required bool detailed}) async {
    backend.invalidateSyncPull();
    final entries = await backend.fetchLogEntryDtos();
    final categories = await backend.fetchLogCategories();
    final goalsCategoryId = resolveSummaryCategoryId(categories,
        name: 'Goals & Habits', fallbackId: 4);
    if (goalsCategoryId == null) return HabitWriteOutcome.noAnswer;
    final todayStr = dateStrOf(at);
    for (final e in entries) {
      if (e.categoryId == goalsCategoryId &&
          e.body.trim() == body &&
          dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) ==
              todayStr) {
        // Already logged — exactly one entry stands.
        return HabitWriteOutcome.success;
      }
    }
    // GAP-18: fresh id = a random v4 UUID (was max + 1, the
    // per-device scheme that collided across phones).
    final entry = QuickLogEntry(
      id: generateUuidV4(),
      categoryId: goalsCategoryId,
      body: body,
      chips: '[]',
      manualText: '',
      timestamp: at.millisecondsSinceEpoch,
    );
    final outcome = detailed
        ? await backend.postLogEntriesDetailed([entry])
        : (await backend.postLogEntries([entry])
            ? HabitWriteOutcome.success
            : HabitWriteOutcome.noAnswer);
    if (outcome == HabitWriteOutcome.success) backend.invalidateSyncPull();
    return outcome;
  }

  /// Mirrors an accepted check-in to History. Both surfaces use this
  /// write, which leaves an existing completion entry in place.
  Future<bool> postHabitCompletionEntry(String habitTitle,
          {DateTime? now}) =>
      _postCompletionEntry(
          habitCompletionBody(habitTitle), now ?? DateTime.now());

  /// Package B — [postHabitCompletionEntry] with the failure class
  /// kept (see [HabitWriteOutcome]), for the Habits screen's
  /// check-in copy. Same serialized section, same idempotence; any
  /// 2xx is success. Daily Summary keeps the bool form.
  Future<HabitWriteOutcome> postHabitCompletionEntryDetailed(
          String habitTitle,
          {DateTime? now}) =>
      _runEntryWrite(() => _postCompletionEntryLocked(
          habitCompletionBody(habitTitle), now ?? DateTime.now(),
          detailed: true));

  /// Removes today's standing completion entry for [habitTitle]
  /// (the un-complete mirror of [postHabitCompletionEntry], and
  /// the same record the founder's delete-in-History undo removes
  /// by hand). Idempotent: no standing entry is already the
  /// un-completed state, and reads true. False only when the
  /// category cannot be resolved or the delete fails.
  Future<bool> deleteHabitCompletionEntry(String habitTitle,
          {DateTime? now}) async =>
      await _runEntryWrite(() => _deleteHabitCompletionEntryLocked(
          habitTitle, now ?? DateTime.now(),
          detailed: false)) ==
      HabitWriteOutcome.success;

  /// Package B — [deleteHabitCompletionEntry] with the failure
  /// class kept (see [HabitWriteOutcome]), for the Habits screen's
  /// check-in copy. Daily Summary keeps the bool form.
  Future<HabitWriteOutcome> deleteHabitCompletionEntryDetailed(
          String habitTitle,
          {DateTime? now}) =>
      _runEntryWrite(() => _deleteHabitCompletionEntryLocked(
          habitTitle, now ?? DateTime.now(),
          detailed: true));

  /// The body of [deleteHabitCompletionEntry], run inside
  /// [_runEntryWrite]'s serialized section. [detailed] as in
  /// [_postCompletionEntryLocked].
  Future<HabitWriteOutcome> _deleteHabitCompletionEntryLocked(
      String habitTitle, DateTime at,
      {required bool detailed}) async {
    backend.invalidateSyncPull();
    final entries = await backend.fetchLogEntryDtos();
    final categories = await backend.fetchLogCategories();
    final goalsCategoryId = resolveSummaryCategoryId(categories,
        name: 'Goals & Habits', fallbackId: 4);
    if (goalsCategoryId == null) return HabitWriteOutcome.noAnswer;
    final body = habitCompletionBody(habitTitle);
    final todayStr = dateStrOf(at);
    for (final e in entries) {
      if (e.categoryId == goalsCategoryId &&
          e.body.trim() == body &&
          dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) ==
              todayStr) {
        final outcome = detailed
            ? await backend.deleteLogEntryDetailed(e.id)
            : (await backend.deleteLogEntry(e.id)
                ? HabitWriteOutcome.success
                : HabitWriteOutcome.noAnswer);
        if (outcome == HabitWriteOutcome.success) {
          backend.invalidateSyncPull();
        }
        return outcome;
      }
    }
    // Nothing stands — already un-completed.
    return HabitWriteOutcome.success;
  }

  // Reminders train (Dec 1, 2026): the loader's reminder
  // checkbox action (Round 41's setReminderCompleted) is REMOVED
  // with the reminder plan items themselves — reminders are
  // notifications only and have no completion path here. The
  // plan store's per-day reminder set remains readable for
  // stored-state compatibility; nothing writes it from the
  // summary anymore.

  /// Checks a habit in or out and mirrors the accepted write to History.
  /// Returns false only when the habit log itself fails. Once the
  /// log lands, the check-in stands: a failed History mirror (a
  /// flaky connection on `POST`/`DELETE /api/sync/entries`) no
  /// longer reports the toggle as failed. Reporting it failed made
  /// the Daily Summary restore a row the server already counted
  /// done, and the drain reload then removed it again, so the row
  /// flickered back in and out (Dec 19, 2026).
  Future<bool> setHabitCompleted(TodayPlanItem item, bool completed,
      {DateTime? now, VoidCallback? onHabitNotFound, VoidCallback? onPrimaryLanded}) async {
    final at = now ?? DateTime.now();
    final actionOwner = await _email();
    HabitWriteOutcome outcome;
    try {
      outcome = await backend.logHabitWithOutcome(
        habitId: item.habitId,
        date: dateStrOf(at),
        completed: completed,
        onHabitNotFound: onHabitNotFound,
      );
    } catch (_) {
      outcome = HabitWriteOutcome.noAnswer;
    }
    if (outcome == HabitWriteOutcome.noAnswer) {
      // Offline-streak package (Dec 19, 2026): no answer means no
      // connection. The check-in waits in the habit outbox with the
      // moment it was tapped and the day it belongs to, and counts
      // on this phone right away; it is delivered (still dated
      // today) when the connection returns.
      if (await _email() != actionOwner) return false;
      final staged = await outbox.stage(
        PendingHabitLog(
          habitId: item.habitId,
          title: item.title,
          date: dateStrOf(at),
          completed: completed,
          at: at,
        ),
        owner: actionOwner,
      );
      if (staged && await _email() == actionOwner) onPrimaryLanded?.call();
      return staged;
    }
    if (outcome != HabitWriteOutcome.success) return false;
    var rosterChanged = false;
    // The check-in itself is authoritative. Update the existing confirmed
    // roster before its History mirror or reminder bridge can stall.
    if (await _email() == actionOwner) {
      try {
        await offlineSnapshot.applyConfirmedHabitLog(
          habitId: item.habitId, date: dateStrOf(at), completed: completed,
          owner: actionOwner,
        );
        rosterChanged = true;
      } catch (_) {}
      onPrimaryLanded?.call();
    }
    try {
      // Mirror the accepted check-in to History before the notification
      // projection, whose bridge can stall. Its verdict no longer
      // decides the toggle's: the habit log already landed.
      completed
          ? await postHabitCompletionEntry(item.title, now: at)
          : await deleteHabitCompletionEntry(item.title, now: at);
    } catch (_) {
      // A throwing mirror is a failed mirror: the check-in stands.
    }
    // The whole-history display snapshot is written here, behind the
    // completion, never between the check-in and the streak screen.
    if (rosterChanged) unawaited(offlineSnapshot.persistNow());
    try {
      // The habit-side write landed, so the habit daily aggregate
      // reminder re-projects (this path previously triggered no
      // notification sync at all): completing the last habit
      // drops tonight's 19:00 one-shot, un-completing re-arms it.
      // It runs even when the entry write failed — the habit log,
      // which is what its gate reads, already changed — and it is
      // bounded, so a stalled bridge can never hold the check-off
      // (or the card's chain behind it) hostage; the projection
      // self-heals at the next sync.
      // In order: the card can start the next check-in before this
      // one's housekeeping ends, and an older projection must not
      // land last.
      final resync = _reminderResyncChain
          .then((_) => _resyncHabitDailyReminderBounded(at));
      _reminderResyncChain = resync;
      await resync;
    } catch (_) {
      // Housekeeping never fails a landed habit write.
    }
    return true;
  }

  /// [_resyncHabitDailyReminder] with a hard bound (Dad's field
  /// reports, Dec 6, 2026): the re-projection is housekeeping
  /// behind a completion write, so a bridge call that stalls can
  /// delay it by at most this long. On expiry the write's verdict
  /// stands on the records that already landed; the abandoned
  /// projection is idempotent and re-runs at the next sync.
  Future<void> _resyncHabitDailyReminderBounded(DateTime at) async {
    try {
      await _resyncHabitDailyReminder(at)
          .timeout(const Duration(seconds: 10), onTimeout: () {
        debugPrint('HabitDailyReminderSync exceeded its bound; '
            'the completion stands and the projection self-heals '
            'at the next sync.');
      });
    } catch (_) {
      // _resyncHabitDailyReminder never throws by contract; this
      // is a defensive last resort — housekeeping never fails a
      // habit write.
    }
  }

  /// Re-projects the habit daily aggregate reminder from the
  /// post-write habits list (see
  /// [ReminderSync.syncHabitDailyOnly]). The list is a FRESH
  /// fetch — [TabsBackend.logHabit] invalidates the habits cache
  /// on success, so this reads the server-confirmed state with
  /// the just-landed log in it; the toggle is the pull profile's
  /// `habitReminderEnabled` (an unreadable profile resolves to
  /// OFF — cancel only, never arm on a guess). No-op when no
  /// notification service was wired. Never throws: a notification
  /// failure must not fail a habit write the server accepted
  /// (the habits failure rule — log with the visible code,
  /// swallow, self-heal at the next sync).
  Future<void> _resyncHabitDailyReminder(DateTime at) async {
    final service = notificationService;
    if (service == null) return;
    try {
      final habits = await backend.fetchHabitsOrNull() ?? const [];
      final profile = await backend.fetchProfile();
      final toggle = profile?['habitReminderEnabled'];
      await ReminderSync(service).syncHabitDailyOnly(
        habitEnabled: toggle == true || toggle == 'true',
        habits: habits,
        now: at,
      );
    } on NotificationServiceException catch (e) {
      debugPrint('HabitDailyReminderSync failed: $e');
    } catch (e) {
      debugPrint('HabitDailyReminderSync unexpected failure: $e');
    }
  }

  /// Persist a Summary tap before dispatching its network write. The
  /// encrypted outbox row is the completion receipt; retry always uses
  /// its exact id, and History can still delete the row to undo the tap.
  Future<bool> stageMedicationTap(TodayPlanItem item, DoseStatus status,
      {required DateTime at, String? expectedOwner}) async {
    final context = _medicationContext;
    final day = dateStrOf(at);
    if (context == null || context.day != day ||
        item.kind != PlanItemKind.medication ||
        (status != DoseStatus.taken && status != DoseStatus.skipped) ||
        (expectedOwner != null &&
            LogEntryOutbox.normalizeEmail(expectedOwner) != context.owner)) {
      return false;
    }
    final origin = await _captureMedSession();
    if (origin == null || origin.owner != context.owner ||
        origin.generation != context.generation) {
      return false;
    }
    final queue = LogEntryOutbox.instance;
    try {
      final ready = await sessionStore.withCredentials((generation) async {
        if (generation != origin.generation ||
            LogEntryOutbox.normalizeEmail(await sessionStore.readEmail()) !=
                origin.owner ||
            (await sessionStore.readToken())?.trim().isNotEmpty != true) {
          return false;
        }
        if (queue.isLoaded && queue.ownerEmail != null &&
            queue.ownerEmail != origin.owner) {
          return false;
        }
        await queue.load(ownerEmail: origin.owner);
        if (!queue.isLoaded || queue.ownerEmail != origin.owner) return false;
        final base = _medicationLogBody(item);
        final skipped = '[Corrected to Skipped] $base';
        final body = status == DoseStatus.taken ? base : skipped;
        final entries = await queue.mergeDurablyForOwner(
            context.entries, origin.owner);
        QuickLogEntry? correction;
        for (final entry in entries) {
          if (entry.categoryId != context.category ||
              dateStrOf(DateTime.fromMillisecondsSinceEpoch(entry.timestamp)) != day) {
            continue;
          }
          if (entry.body.trim() == body) return true;
          if (status == DoseStatus.skipped && entry.body.trim() == base) {
            correction = entry;
          }
        }
        final entry = QuickLogEntry(
          id: correction?.id ?? generateUuidV4(),
          categoryId: context.category,
          body: body,
          chips: correction?.chips ?? '[]',
          manualText: correction?.manualText ?? '',
          timestamp: correction?.timestamp ?? at.millisecondsSinceEpoch,
        );
        return queue.stage(entry,
          serverKnown: correction != null &&
              (queue.recordFor(correction.id)?.serverKnown ?? true),
          ownerEmail: origin.owner, requireOwnerMatch: true);
      });
      if (ready) {
        // Deliberately outside the credential lock: a stalled POST
        // cannot hold a later tap's local stage.
        unawaited(TabsBackend.forSession(origin.generation, () async {
          try {
            await queue.flush(backend,
              mayContinue: () => queue.ownerEmail == origin.owner);
          } catch (_) {
            // A failed send remains durable for the next sync/retry.
          }
        }));
      }
      return ready;
    } catch (_) {
      return false;
    }
  }

  /// Medication Take / Skip — native `markMedicationAction` →
  /// `ScheduledDoseRepository.recordDoseAction`:
  /// - the action itself is recorded device-locally (plan store);
  /// - TAKEN also posts the synced "Took {name} {dose}" log entry in
  ///   the Medication category (fresh id = max + 1, round-19 rule);
  /// - SKIPPED after a take rewrites that entry's body with the
  ///   "[Corrected to Skipped] " prefix (byte-identical to R35);
  /// - SKIPPED from pending (Round 41): native creates no entry
  ///   there, but the founder's "everything checked off is logged"
  ///   rule requires one — the entry is posted directly in its
  ///   corrected shape, "[Corrected to Skipped] Took {name} {dose}",
  ///   so exactly one entry stands for the skip, in the same body
  ///   the take→skip path leaves behind.
  /// - undo (→ PENDING) leaves the entry, as native does; Round 41
  ///   removes the in-card Undo affordance — the founder's undo is
  ///   deleting the log entry in History, which restores the dose.
  /// The local record happens even if the entry post fails — native's
  /// occurrence write is local-first the same way.
  ///
  /// C-07 (Pass 2 audit): a failed entry write is NOT dropped. The
  /// pre-fix code ignored `postLogEntries`' bool result (production
  /// returns false on HTTP failure instead of throwing), swallowed
  /// throws in a bare catch, and skipped the post entirely when the
  /// category failed to resolve — so the entry vanished in-session
  /// with no History row for the founder's delete-to-undo to act on.
  /// Every failure path now stages the constructed entry in
  /// [LogEntryOutbox] (the quick-log/history pattern), where it
  /// survives restart and flushes on the next sync trigger.
  Future<void> setMedicationAction(TodayPlanItem item, DoseStatus status,
      {DateTime? now, VoidCallback? onPrimaryLanded}) async {
    final at = now ?? DateTime.now();
    final todayStr = dateStrOf(at);
    final email = await _email();
    final origin = await _captureMedSession();
    if (origin != null && origin.owner != LogEntryOutbox.normalizeEmail(email)) {
      return;
    }
    await planStore.setMedAction(
      email: email,
      todayStr: todayStr,
      medKey: item.medKey,
      slot: item.slot,
      status: status,
    );
    if (status != DoseStatus.taken && status != DoseStatus.skipped) {
      return;
    }
    // Verify the device-local action really landed before the completion
    // trigger; history delivery below may wait on a failed sync pull.
    final verified = await planStore.load(email: email, todayStr: todayStr);
    if (verified.medActions[TodayPlanStore.medActionKey(item.medKey, item.slot)] == status &&
        await _email() == email &&
        (origin == null || await _captureMedSession() == origin)) {
      onPrimaryLanded?.call();
    }
    // The fetch → allocate → deliver section runs inside the
    // loader's serialized entry-write chain (see [_runEntryWrite]):
    // its snapshot, its maxId allocation, and the outbox staging
    // that inherits both can never interleave with another
    // completion's. The device-local record above stays OUTSIDE
    // the chain — it must land even when the entry write fails.
    // The local plan may be usable while disconnected, but a history
    // write/retry must belong to the action's authenticated session.
    if (origin == null) return;
    await _runEntryWrite(() => TabsBackend.forSession(origin.generation, () async {
      if (await _captureMedSession() != origin) return;
      backend.invalidateSyncPull();
      var entries = const <QuickLogEntry>[];
      var categories = const <QuickLogCategory>[];
      try {
        entries = await backend.fetchLogEntryDtos();
        categories = await backend.fetchLogCategories();
      } catch (_) {
        // The production reads degrade to [] on pull failure rather
        // than throwing; a throwing read lands in the same place —
        // no entries, no categories — and the null-category staging
        // path below handles it.
        entries = const <QuickLogEntry>[];
        categories = const <QuickLogCategory>[];
      }
      if (await _captureMedSession() != origin) return;
      final dose = item.dose.trim();
      final doseSuffix = dose.isNotEmpty ? ' $dose' : '';
      final body = status == DoseStatus.taken
          ? 'Took ${item.title}$doseSuffix'
          : '[Corrected to Skipped] Took ${item.title}$doseSuffix';
      final medCategoryId = resolveSummaryCategoryId(categories,
          name: 'Medication', fallbackId: 8);
      if (medCategoryId == null) {
        // The pull failed (or carries no Medication category), so the
        // post cannot even be attempted and any standing "Took …" row
        // is unknowable. Stage the entry the action would have created
        // (the skip-from-pending shape for a skip) under the native
        // seeded Medication id — the same fallback
        // [resolveSummaryCategoryId] matches when the category row
        // exists — so the log is recovered on the next flush instead
        // of being silently dropped.
        await _stageNewMedEntry(
          origin: origin,
          categoryId: '8',
          body: body,
          timestamp: at.millisecondsSinceEpoch,
        );
        backend.invalidateSyncPull();
        return;
      }
      final took = _findTookEntry(item.title, entries, medCategoryId, at);
      if (status == DoseStatus.taken && took != null) {
        // Already logged — exactly one entry stands (idempotent).
        backend.invalidateSyncPull();
        return;
      }
      final QuickLogEntry entry;
      final bool serverKnown;
      if (status == DoseStatus.skipped && took != null) {
        entry = QuickLogEntry(
          id: took.id,
          categoryId: took.categoryId,
          body: '[Corrected to Skipped] ${took.body}',
          chips: took.chips,
          manualText: took.manualText,
          timestamp: took.timestamp,
        );
        serverKnown = true;
      } else {
        // A take with no standing entry, or a Round 41 skip from
        // pending (logged directly in the corrected shape — see the
        // method doc).
        // GAP-18: the new entry's id is a client-generated random
        // v4 UUID — never maxId+1, which collided across devices
        // logging offline. This is a DIRECT post, so the id is
        // generated locally: a UUID needs no allocator state, and
        // routing the post through the outbox's load gate would
        // silently drop the take whenever the outbox disk load
        // failed, even though the post itself could have landed.
        // (The outbox allocator remains the id source for
        // stage-first flows, where the owner-bound load matters.)
        entry = QuickLogEntry(
          id: generateUuidV4(),
          categoryId: medCategoryId,
          body: body,
          chips: '[]',
          manualText: '',
          timestamp: at.millisecondsSinceEpoch,
        );
        serverKnown = false;
      }
      await _deliverMedEntry(entry, origin: origin, serverKnown: serverKnown);
      backend.invalidateSyncPull();
    }));
  }

  Future<({String owner, int generation})?> _captureMedSession() async {
    try {
      return await backend.captureCoachActionSession();
    } catch (_) {
      return null;
    }
  }

  /// Posts one medication entry. A lost response is not proof that the
  /// server did not receive it. On failure, stage the **exact** original
  /// entry (including its UUID), so a later idempotent upsert cannot create
  /// a duplicate dose record.
  Future<void> _deliverMedEntry(
    QuickLogEntry entry, {
    required ({String owner, int generation}) origin,
    required bool serverKnown,
  }) async {
    if (await _captureMedSession() != origin) return;
    var ok = false;
    try {
      ok = await backend.postLogEntries([entry]);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      await _stageMedEntry(entry, origin: origin, serverKnown: serverKnown);
    }
  }

  /// A missing category means no POST was attempted; only this path
  /// constructs a new UUID and uses the seeded Medication category.
  Future<void> _stageNewMedEntry({
    required ({String owner, int generation}) origin,
    required String categoryId,
    required String body,
    required int timestamp,
  }) =>
      _stageMedEntry(
        QuickLogEntry(
          id: generateUuidV4(),
          categoryId: categoryId,
          body: body,
          chips: '[]',
          manualText: '',
          timestamp: timestamp,
        ),
        origin: origin,
        serverKnown: false,
      );

  /// Stage under the original credential generation, not whichever user
  /// signs in while the direct POST is awaiting its response. The owner
  /// check and durable outbox stage run under the session lock; a failed
  /// blob load leaves the queue intact and never claims the entry synced.
  Future<void> _stageMedEntry(
    QuickLogEntry entry, {
    required ({String owner, int generation}) origin,
    required bool serverKnown,
  }) async {
    try {
      await sessionStore.withCredentials((generation) async {
        if (generation != origin.generation ||
            LogEntryOutbox.normalizeEmail(await sessionStore.readEmail()) !=
                origin.owner ||
            (await sessionStore.readToken())?.trim().isNotEmpty != true) {
          return;
        }
        final queue = LogEntryOutbox.instance;
        // A late write must not rebind or erase a different owner's queue.
        if (queue.isLoaded && queue.ownerEmail != null &&
            queue.ownerEmail != origin.owner) {
          return;
        }
        await queue.load(ownerEmail: origin.owner);
        if (!queue.isLoaded || queue.ownerEmail != origin.owner) return;
        await queue.stage(entry, serverKnown: serverKnown,
            ownerEmail: origin.owner, requireOwnerMatch: true);
      });
    } catch (_) {
      // The local plan action is independent of the failed history
      // delivery. Never crash or overwrite an unreadable queue.
    }
  }

  QuickLogEntry? _findTookEntry(String medName, List<QuickLogEntry> entries,
      String medCategoryId, DateTime now) {
    final todayStr = dateStrOf(now);
    for (final e in entries) {
      if (e.categoryId != medCategoryId) continue;
      if (dateStrOf(DateTime.fromMillisecondsSinceEpoch(e.timestamp)) !=
          todayStr) {
        continue;
      }
      final body = e.body.trim();
      if (body.startsWith('[Corrected to Skipped]')) continue;
      if (body == 'Took $medName' || body.startsWith('Took $medName ')) {
        return e;
      }
    }
    return null;
  }
}
