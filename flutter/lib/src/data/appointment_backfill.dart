import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'calendar_service.dart';
import 'health_record_models.dart';
import 'health_records_repository.dart';

/// Backfilling past appointments from the calendar.
///
/// The user names an event title (and optionally a calendar and a
/// provider), Bandit proposes it, and on approval this reads the
/// window, turns every exact-title match that has already happened
/// into a COMPLETED health record, and files it.
///
/// What it will not do:
/// - It never reads without granted permission, and a permission gap
///   is reported as a permission gap, never as "none found".
/// - It only matches the exact title the user named (the bridge
///   enforces this too), so nothing else on the calendar is read.
/// - It never files a future event. A completed record means the care
///   actually happened.
/// - Each record's id is derived from the event, so re-running the
///   same backfill adds nothing the second time.
class AppointmentBackfill {
  AppointmentBackfill({
    required HealthRecordsRepository repository,
    CalendarService? calendar,
    DateTime Function()? now,
    Future<String?> Function()? timezoneName,
  }) : _repository = repository, // ignore: prefer_initializing_formals
       _calendar = calendar ?? CalendarService(),
       _now = now ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _timezoneName = timezoneName;

  final HealthRecordsRepository _repository;
  final CalendarService _calendar;
  final DateTime Function() _now;
  final Future<String?> Function()? _timezoneName;

  /// How far back a backfill may look, in months. The coach's tag
  /// carries a number; anything outside this range is clamped.
  static const int minMonths = 1;
  static const int maxMonths = 60;

  /// Deterministic clinical client id for one backfilled event, so a
  /// second run of the same backfill creates nothing.
  static String eventId({required String title, required int startMillis}) {
    final normalized = title.trim().toLowerCase().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    final digest = sha256.convert(utf8.encode(normalized)).toString();
    return 'bf-$startMillis-${digest.substring(0, 16)}';
  }

  /// Reads the window and works out what would be filed, without
  /// writing anything.
  Future<AppointmentBackfillPlan> plan(AppointmentBackfillRequest request) async {
    final title = request.title.trim();
    if (title.isEmpty) {
      return const AppointmentBackfillPlan.failed(
        AppointmentBackfillStatus.invalid,
      );
    }
    final now = _now();
    final months = request.monthsBack.clamp(minMonths, maxMonths);
    final start = DateTime(now.year, now.month - months, now.day);

    final List<CalendarHistoryItem> rows;
    try {
      final status = await _calendar.getPermissionStatus();
      if (!status.read) {
        return const AppointmentBackfillPlan.failed(
          AppointmentBackfillStatus.permissionMissing,
        );
      }
      rows = await _calendar.queryEventsInRange(
        title: title,
        calendarName: request.calendarName,
        start: start,
        end: now,
      );
    } on CalendarException catch (e) {
      return AppointmentBackfillPlan.failed(
        e.code == 'PERMISSION_DENIED'
            ? AppointmentBackfillStatus.permissionMissing
            : e.code == 'CALENDAR_NOT_FOUND'
            ? AppointmentBackfillStatus.calendarNotFound
            : AppointmentBackfillStatus.unavailable,
        failureCode: e.code,
      );
    } catch (_) {
      return const AppointmentBackfillPlan.failed(
        AppointmentBackfillStatus.unavailable,
      );
    }

    final HealthRecordsSnapshot snapshot;
    try {
      snapshot = await _repository.read();
    } on ClinicalEventException catch (e) {
      return AppointmentBackfillPlan.failed(
        AppointmentBackfillStatus.writeFailed,
        failureCode: e.code,
      );
    }
    if (!snapshot.editable) {
      return const AppointmentBackfillPlan.failed(
        AppointmentBackfillStatus.writeFailed,
        failureCode: 'stale',
      );
    }
    final known = {
      for (final record in snapshot.records) record.event.clientEventId,
    };

    final zone = await _zone();
    final drafts = <HealthRecordDraft>[];
    var skipped = 0;
    for (final row in rows) {
      final id = eventId(title: row.title, startMillis: row.startMillis);
      if (known.contains(id)) {
        skipped++;
        continue;
      }
      final draft = _draft(row, request, id, zone, now);
      if (draft == null) {
        skipped++;
        continue;
      }
      drafts.add(draft);
      known.add(id);
    }
    return AppointmentBackfillPlan(
      status: AppointmentBackfillStatus.ready,
      drafts: drafts,
      matched: rows.length,
      skipped: skipped,
      calendarName: rows.isEmpty ? request.calendarName : rows.first.calendarName,
    );
  }

  /// Files a plan's drafts. Returns how many landed; stops at the
  /// first refusal so a half-written backfill is visible rather than
  /// silent.
  Future<AppointmentBackfillOutcome> apply(AppointmentBackfillPlan plan) async {
    var created = 0;
    for (final draft in plan.drafts) {
      try {
        // The repository refuses a create off a stale snapshot, so
        // each write but the first needs its own read in front.
        if (created > 0) await _repository.read();
        await _repository.create(draft);
        created++;
      } on ClinicalEventException catch (e) {
        return AppointmentBackfillOutcome(
          created: created,
          total: plan.drafts.length,
          failureCode: e.code,
        );
      } catch (_) {
        return AppointmentBackfillOutcome(
          created: created,
          total: plan.drafts.length,
          failureCode: 'transport',
        );
      }
    }
    return AppointmentBackfillOutcome(
      created: created,
      total: plan.drafts.length,
    );
  }

  /// One calendar row as a completed record, or null when it cannot be
  /// expressed honestly (a future event, or timing the completed-event
  /// contract refuses).
  HealthRecordDraft? _draft(
    CalendarHistoryItem row,
    AppointmentBackfillRequest request,
    String id,
    String? zone,
    DateTime now,
  ) {
    final startUtc = DateTime.fromMillisecondsSinceEpoch(
      row.startMillis,
      isUtc: true,
    );
    if (!startUtc.isBefore(now.toUtc())) return null;
    final localDate = row.allDay
        ? HealthRecordDraft.dateKey(startUtc)
        : HealthRecordDraft.dateKey(
            zone == null
                ? startUtc.toLocal()
                : ClinicalTiming.local(startUtc, zone),
          );
    final end = row.endMillis == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(row.endMillis!, isUtc: true);
    // Actual timing is kept only when the contract accepts it whole:
    // a zone, both ends, an end in the past. Otherwise the record
    // carries its date alone rather than a guessed instant.
    final keepTiming =
        !row.allDay &&
        zone != null &&
        end != null &&
        end.isAfter(startUtc) &&
        end.isBefore(now.toUtc());
    try {
      return HealthRecordDraft.completed(
        kind: request.kind,
        localDate: localDate,
        confirmedCompleted: true,
        clientEventId: id,
        timezone: keepTiming ? zone : null,
        startAt: keepTiming ? startUtc : null,
        endAt: keepTiming ? end : null,
        source: ClinicalSource.backfill,
        providerLabel: request.providerLabel,
        now: now,
      );
    } on FormatException {
      // Timing the contract refuses (a span over its cap, an end on a
      // later day): keep the date-only record rather than nothing.
      if (!keepTiming) return null;
      try {
        return HealthRecordDraft.completed(
          kind: request.kind,
          localDate: localDate,
          confirmedCompleted: true,
          clientEventId: id,
          source: ClinicalSource.backfill,
          providerLabel: request.providerLabel,
          now: now,
        );
      } on FormatException {
        return null;
      }
    }
  }

  Future<String?> _zone() async {
    final name = await _timezoneName?.call();
    if (name == null || name.isEmpty) return null;
    try {
      ClinicalTiming.location(name);
      return name;
    } on FormatException {
      return null;
    }
  }
}

/// What the user asked Bandit to backfill.
class AppointmentBackfillRequest {
  final String title;
  final String? calendarName;
  final int monthsBack;
  final String? providerLabel;
  final HealthRecordKind kind;

  const AppointmentBackfillRequest({
    required this.title,
    this.calendarName,
    this.monthsBack = 12,
    this.providerLabel,
    this.kind = HealthRecordKind.officeVisit,
  });
}

enum AppointmentBackfillStatus {
  /// The plan was built and can be filed.
  ready,

  /// READ_CALENDAR is not granted. NEVER reported as "none found".
  permissionMissing,

  /// No calendar carries the name the user gave.
  calendarNotFound,

  /// The bridge failed. Nothing was read.
  unavailable,

  /// The health records route refused the read.
  writeFailed,

  /// The request itself made no sense (no title).
  invalid,
}

class AppointmentBackfillPlan {
  final AppointmentBackfillStatus status;
  final List<HealthRecordDraft> drafts;

  /// Calendar rows the title matched.
  final int matched;

  /// Matches not filed: already there, or still in the future.
  final int skipped;

  /// The calendar the matches came from, when the rows said.
  final String? calendarName;
  final String? failureCode;

  const AppointmentBackfillPlan({
    required this.status,
    this.drafts = const [],
    this.matched = 0,
    this.skipped = 0,
    this.calendarName,
    this.failureCode,
  });

  const AppointmentBackfillPlan.failed(this.status, {this.failureCode})
    : drafts = const [],
      matched = 0,
      skipped = 0,
      calendarName = null;

  bool get ready => status == AppointmentBackfillStatus.ready;
  bool get hasWork => ready && drafts.isNotEmpty;
}

class AppointmentBackfillOutcome {
  final int created;
  final int total;
  final String? failureCode;

  const AppointmentBackfillOutcome({
    required this.created,
    required this.total,
    this.failureCode,
  });

  bool get complete => failureCode == null && created == total;
}
