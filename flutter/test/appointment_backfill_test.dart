import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/appointment_backfill.dart';
import 'package:tabs_lab/src/data/calendar_service.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

class _BackfillBackend extends TabsBackend {
  int generation = 1;
  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async =>
      (owner: 'fixture@example.test', generation: generation);
  @override
  Future<String?> readEmail() async => 'fixture@example.test';
  @override
  Future<bool> syncCoachSessions(List<Map<String, dynamic>> sessions) async => true;
  @override
  Future<bool> syncCoachMessages(List<Map<String, dynamic>> messages) async => true;
  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => {'profile': <String, dynamic>{}};
  @override
  Future<Map<String, dynamic>?> postAi(String path, Map<String, dynamic> body) async =>
      {'result': 'Ordinary reply'};
}

class _Repository extends HealthRecordsRepository {
  _Repository({this.createFailure, this.failAfter});
  final String? createFailure;

  /// Fails only once this many creates have landed.
  final int? failAfter;
  bool current = true;
  bool cached = false;
  final rows = <HealthRecord>[];

  @override
  bool get active => current;

  @override
  Future<HealthRecordsSnapshot> read() async => HealthRecordsSnapshot(
    records: rows,
    freshness: cached
        ? HealthRecordsFreshness.saved
        : HealthRecordsFreshness.live,
  );

  @override
  Future<void> create(HealthRecordDraft draft) async {
    if (createFailure != null && (failAfter == null || rows.length >= failAfter!)) {
      throw ClinicalEventException(createFailure!);
    }
    rows.add(HealthRecord(id: 'rec-${rows.length}', event: draft));
  }

  @override
  Future<void> update(HealthRecord record, HealthRecordDraft draft) async {}

  @override
  Future<void> delete(HealthRecord record) async {}

  @override
  Future<ClinicalMcpGrant> readGrant() async => const ClinicalMcpGrant(false, 1);

  @override
  Future<ClinicalMcpGrant> setGrant(bool enabled) async =>
      const ClinicalMcpGrant(false, 1);
}

class _FakeCalendar implements CalendarService {
  _FakeCalendar({this.read = true, this.rows = const [], this.throwCode});
  bool read;
  List<CalendarHistoryItem> rows;
  String? throwCode;
  String? lastTitle;
  String? lastCalendar;
  DateTime? lastStart;
  DateTime? lastEnd;

  @override
  Future<CalendarPermissionStatus> getPermissionStatus() async =>
      CalendarPermissionStatus(read: read, write: read);

  @override
  Future<List<CalendarHistoryItem>> queryEventsInRange({
    required String title,
    String? calendarName,
    required DateTime start,
    required DateTime end,
  }) async {
    lastTitle = title;
    lastCalendar = calendarName;
    lastStart = start;
    lastEnd = end;
    final code = throwCode;
    if (code != null) throw CalendarException(code, 'bridge says no');
    return rows;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('not used in this test');
}

CalendarHistoryItem _row(
  DateTime start, {
  String title = "Tyson's appointment",
  DateTime? end,
  bool allDay = false,
  String? calendarName = 'Family',
}) => CalendarHistoryItem(
  title: title,
  startMillis: start.millisecondsSinceEpoch,
  endMillis: end?.millisecondsSinceEpoch,
  allDay: allDay,
  calendarName: calendarName,
);

void main() {
  final now = DateTime.utc(2026, 12, 31, 20);
  DateTime fixedNow() => now;

  AppointmentBackfill build(_Repository repo, _FakeCalendar calendar) =>
      AppointmentBackfill(
        repository: repo,
        calendar: calendar,
        now: fixedNow,
        timezoneName: () async => 'America/Denver',
      );

  const request = AppointmentBackfillRequest(
    title: "Tyson's appointment",
    calendarName: 'Family',
    monthsBack: 12,
    providerLabel: 'Dr. Brad',
  );

  group('plan', () {
    test('asks the bridge for the window, title and calendar', () async {
      final calendar = _FakeCalendar();
      await build(_Repository(), calendar).plan(request);
      expect(calendar.lastTitle, "Tyson's appointment");
      expect(calendar.lastCalendar, 'Family');
      expect(calendar.lastEnd, now);
      expect(calendar.lastStart, DateTime(2025, 12, 31));
    });

    test('months back is clamped to the allowed range', () async {
      final calendar = _FakeCalendar();
      await build(_Repository(), calendar).plan(
        const AppointmentBackfillRequest(title: 'x', monthsBack: 9999),
      );
      expect(
        calendar.lastStart,
        DateTime(2026 - (AppointmentBackfill.maxMonths ~/ 12), 12, 31),
      );
    });

    test('past events become completed records with the provider', () async {
      final repo = _Repository();
      final calendar = _FakeCalendar(
        rows: [
          _row(
            DateTime.utc(2026, 6, 10, 16),
            end: DateTime.utc(2026, 6, 10, 17),
          ),
          _row(DateTime.utc(2026, 9, 2, 15)),
        ],
      );
      final plan = await build(repo, calendar).plan(request);

      expect(plan.status, AppointmentBackfillStatus.ready);
      expect(plan.drafts, hasLength(2));
      expect(plan.matched, 2);
      final first = plan.drafts.first;
      expect(first.localDate, '2026-06-10');
      expect(first.providerLabel, 'Dr. Brad');
      expect(first.source, ClinicalSource.backfill);
      expect(first.kind, HealthRecordKind.officeVisit);
      expect(first.startAt, DateTime.utc(2026, 6, 10, 16));
      expect(first.endAt, DateTime.utc(2026, 6, 10, 17));
      expect(first.timezone, 'America/Denver');
      // No end time on the calendar row: the date stands alone rather
      // than an invented instant.
      expect(plan.drafts.last.startAt, isNull);
      expect(plan.drafts.last.localDate, '2026-09-02');
    });

    test('a future event is never filed as completed', () async {
      final repo = _Repository();
      final plan = await build(
        repo,
        _FakeCalendar(rows: [_row(now.add(const Duration(days: 3)))]),
      ).plan(request);
      expect(plan.drafts, isEmpty);
      expect(plan.skipped, 1);
    });

    test('an already recorded event is skipped', () async {
      final repo = _Repository();
      final calendar = _FakeCalendar(rows: [_row(DateTime.utc(2026, 6, 10, 16))]);
      final backfill = build(repo, calendar);
      final first = await backfill.plan(request);
      await backfill.apply(first);
      expect(repo.rows, hasLength(1));

      final second = await backfill.plan(request);
      expect(second.drafts, isEmpty);
      expect(second.skipped, 1);
      expect(second.matched, 1);
    });

    test('a missing permission never reads as nothing found', () async {
      final plan = await build(
        _Repository(),
        _FakeCalendar(read: false),
      ).plan(request);
      expect(plan.status, AppointmentBackfillStatus.permissionMissing);
      expect(plan.matched, 0);
    });

    test('an unknown calendar is reported as such', () async {
      final plan = await build(
        _Repository(),
        _FakeCalendar(throwCode: 'CALENDAR_NOT_FOUND'),
      ).plan(request);
      expect(plan.status, AppointmentBackfillStatus.calendarNotFound);
    });

    test('any other bridge failure is unavailable', () async {
      final plan = await build(
        _Repository(),
        _FakeCalendar(throwCode: 'CALENDAR_READ_FAILED'),
      ).plan(request);
      expect(plan.status, AppointmentBackfillStatus.unavailable);
    });

    test('a saved (non-live) records list refuses the plan', () async {
      final repo = _Repository()..cached = true;
      final plan = await build(
        repo,
        _FakeCalendar(rows: [_row(DateTime.utc(2026, 6, 10, 16))]),
      ).plan(request);
      expect(plan.status, AppointmentBackfillStatus.writeFailed);
      expect(plan.failureCode, 'stale');
    });

    test('an empty title is refused before any read', () async {
      final calendar = _FakeCalendar();
      final plan = await build(
        _Repository(),
        calendar,
      ).plan(const AppointmentBackfillRequest(title: '   '));
      expect(plan.status, AppointmentBackfillStatus.invalid);
      expect(calendar.lastTitle, isNull);
    });
  });

  group('apply', () {
    test('files every draft', () async {
      final repo = _Repository();
      final backfill = build(
        repo,
        _FakeCalendar(
          rows: [
            _row(DateTime.utc(2026, 6, 10, 16)),
            _row(DateTime.utc(2026, 7, 10, 16)),
            _row(DateTime.utc(2026, 8, 10, 16)),
          ],
        ),
      );
      final outcome = await backfill.apply(await backfill.plan(request));
      expect(outcome.created, 3);
      expect(outcome.complete, isTrue);
      expect(repo.rows, hasLength(3));
    });

    test('a partial failure is reported, not hidden', () async {
      final repo = _Repository(createFailure: 'transport', failAfter: 2);
      final backfill = build(
        repo,
        _FakeCalendar(
          rows: [
            _row(DateTime.utc(2026, 6, 10, 16)),
            _row(DateTime.utc(2026, 7, 10, 16)),
            _row(DateTime.utc(2026, 8, 10, 16)),
          ],
        ),
      );
      final outcome = await backfill.apply(await backfill.plan(request));
      expect(outcome.created, 2);
      expect(outcome.total, 3);
      expect(outcome.failureCode, 'transport');
      expect(outcome.complete, isFalse);
    });
  });

  group('ids', () {
    test('are stable per event and differ across events', () {
      final a = AppointmentBackfill.eventId(
        title: "  Tyson's   Appointment ",
        startMillis: 1000,
      );
      final b = AppointmentBackfill.eventId(
        title: "tyson's appointment",
        startMillis: 1000,
      );
      final c = AppointmentBackfill.eventId(
        title: "tyson's appointment",
        startMillis: 2000,
      );
      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, lessThanOrEqualTo(128));
    });
  });

  group('coach tag', () {
    test('parses a backfill proposal', () {
      final parsed = parseCoachMessageContent(
        "Want me to fill those in?\n"
        "[PROPOSE_APPOINTMENT_BACKFILL:Tyson's appointment|Family|12|Dr. Brad]",
      );
      expect(parsed.backfillTitle, "Tyson's appointment");
      expect(parsed.backfillCalendar, 'Family');
      expect(parsed.backfillMonths, 12);
      expect(parsed.backfillProvider, 'Dr. Brad');
      expect(parsed.backfillStatus, CoachProposalStatus.pending);
      expect(parsed.cleanContent, 'Want me to fill those in?');
      expect(pendingProposalKind(parsed), 'backfill');
    });

    test('empty optional fields come back null', () {
      final parsed = parseCoachMessageContent(
        '[PROPOSE_APPOINTMENT_BACKFILL:Cardiology||6|]',
      );
      expect(parsed.backfillTitle, 'Cardiology');
      expect(parsed.backfillCalendar, isNull);
      expect(parsed.backfillMonths, 6);
      expect(parsed.backfillProvider, isNull);
    });

    test('approved and denied states are read back', () {
      expect(
        parseCoachMessageContent('[APPROVED_APPOINTMENT_BACKFILL:x|||]').backfillStatus,
        CoachProposalStatus.approved,
      );
      expect(
        parseCoachMessageContent('[DENIED_APPOINTMENT_BACKFILL:x|||]').backfillStatus,
        CoachProposalStatus.denied,
      );
    });

    test('untrusted userContext never teaches the backfill action grammar', () {
      final on = coachEnrichedUserContext(
        null,
        now: now,
        calendarConnected: true,
      );
      final off = coachEnrichedUserContext(null, now: now);
      expect(on, isNot(contains('PROPOSE_APPOINTMENT_BACKFILL')));
      expect(off, isNot(contains('PROPOSE_APPOINTMENT_BACKFILL')));
    });
  });

  const proposal = 'Review this. [PROPOSE_APPOINTMENT_BACKFILL:Checkup|Household|12|Dr Example]';
  CoachChatMessage visibleDraft(String content) => CoachChatMessage(
    id: 'backfill-card', sessionId: 'fixture-chat', role: 'coach',
    content: content, timestamp: 1,
  );

  test('pending backfill is owner-session fenced just like other actions', () {
    final shown = visibleDraft(proposal);
    expect(stillPresentedBanditDraft(shown, 'backfill', 'fixture-chat', [shown]), isTrue);
    expect(stillPresentedBanditDraft(shown, 'backfill', 'other-chat', [shown]), isFalse);
    expect(stillPresentedBanditDraft(shown, 'backfill', 'fixture-chat', [shown, shown]), isFalse);
    expect(stillPresentedBanditDraft(shown, 'backfill', 'fixture-chat', [
      visibleDraft(proposal.replaceFirst('PROPOSE_', 'APPROVED_')),
    ]), isFalse);
  });

  for (final (connected, ownerChanged, approve, timezoneStalls) in [
    (true, false, true, false),
    (true, false, true, true),
    (false, false, true, false),
    (true, true, true, false),
    (true, false, false, false),
  ]) {
    testWidgets('backfill card: connection=$connected owner changed=$ownerChanged approve=$approve timezone stalls=$timezoneStalls', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      const timezoneChannel = MethodChannel('flutter_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final timezoneReply = Completer<Object?>();
      messenger.setMockMethodCallHandler(timezoneChannel, (call) async {
        if (call.method == 'getLocalTimezone') {
          if (timezoneStalls) return timezoneReply.future;
          return <String, Object?>{'identifier': 'America/Denver'};
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(timezoneChannel, null);
        if (!timezoneReply.isCompleted) timezoneReply.complete(null);
      });
      await tester.binding.setSurfaceSize(const Size(800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final backend = _BackfillBackend();
      final repo = _Repository();
      final calendar = _FakeCalendar(rows: [
        _row(DateTime.now().subtract(const Duration(days: 10)), title: 'Checkup', calendarName: 'Household'),
      ]);
      await tester.pumpWidget(MaterialApp(home: CoachChatScreen(
        accountEmail: 'fixture@example.test', backend: backend, sessionId: 'fixture-chat',
        banditDesign: true,
        // Navigation-time flag deliberately stale; the live resolver wins.
        calendarConnected: !connected, calendarConnectedResolver: () async => connected,
        calendarService: calendar, healthRecordsBuilder: () async => repo,
        initialMessages: [visibleDraft(proposal)],
      )));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(calendar.lastTitle, isNull);
      expect(repo.rows, isEmpty);
      if (ownerChanged) backend.generation++;
      final action = find.text(approve ? 'Approve' : 'Deny');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      if (approve && connected && !ownerChanged) {
        expect(calendar.lastTitle, 'Checkup');
        expect(calendar.lastCalendar, 'Household');
        expect(repo.rows, hasLength(1), reason: tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).join(' | '));
        expect(repo.rows.single.event.providerLabel, 'Dr Example');
        expect(find.text('✓ Backfill Processed'), findsOneWidget);
        expect(find.textContaining('Added 1 past appointment'), findsOneWidget);
      } else {
        expect(calendar.lastTitle, isNull);
        expect(repo.rows, isEmpty);
      }
    });
  }
}
