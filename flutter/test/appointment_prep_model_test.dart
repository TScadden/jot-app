import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_prep.dart';
import 'package:tabs_lab/src/data/appointment_prep_claim.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

// Appointment Prep Automation (Package B) — model-layer tests:
// the due rule (B3, incl. DST day math — run under
// TZ=America/Denver), the pinned fuzzy match matrix (B6), the
// legacy migration (B7), the day-pass prune, re-pick update
// (B8), the per-entry claim, and the Events link (B6).

SettingsStore memStore(Map<String, String> map) => SettingsStore.withStorage(
  read: (k) async => map[k],
  write: (k, v) async => map[k] = v,
  delete: (k) async => map.remove(k)
);

ReportRequestIdentity identity({String focus = 'health'}) =>
    ReportRequestIdentity(
      kind: 'standard',
      focusKey: focus,
      last30Days: false,
      categoryIds: const []
    );

AppointmentPrepEntry entryFor(
  String iso, {
  String id = '1000',
  String state = AppointmentPrepEntry.stateArmed,
  ReportRequestIdentity? ident
}) => AppointmentPrepEntry(
  id: id,
  dateIso: iso,
  identity: ident ?? identity(),
  eventCounterId: null,
  state: state,
  generatedAtMs: null,
  createdAtMs: 1000
);

void main() {
  group('entry JSON (pinned fields)', () {
    test('round-trips with exactly the pinned field names', () {
      final e = entryFor('2026-12-10', id: '42');
      final json = e.toJson();
      expect(json.keys.toSet(), {
        'id',
        'dateIso',
        'identity',
        'eventCounterId',
        'state',
        'generatedAtMs',
        'createdAtMs'
      });
      final back = AppointmentPrepEntry.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>
      );
      expect(back, e);
    });

    test('malformed rows parse to null, never throw', () {
      expect(AppointmentPrepEntry.fromJson(null), isNull);
      expect(AppointmentPrepEntry.fromJson({'id': '1'}), isNull);
      expect(
        AppointmentPrepEntry.fromJson({
          'id': '1',
          'dateIso': '2026-02-31',
          'identity': identity().toJson()
        }),
        isNull,
        reason: 'Feb 31 is not a day'
      );
    });
  });

  group('due rule (B3)', () {
    // Appointment day: Thursday 2026-12-10.
    final e = entryFor('2026-12-10');

    test('not due before day-before 09:00 local', () {
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 8, 23, 59)), isFalse);
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 9, 8, 59)), isFalse);
    });

    test('due from day-before 09:00 through the appointment day end', () {
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 9, 9, 0)), isTrue);
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 10, 0, 0)), isTrue);
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 10, 23, 59)), isTrue);
      expect(appointmentEntryIsDue(e, DateTime(2026, 12, 11, 0, 0)), isFalse);
    });

    test('terminal entries are never due', () {
      final generated = entryFor(
        '2026-12-10',
        state: AppointmentPrepEntry.stateGenerated
      );
      final reminded = entryFor(
        '2026-12-10',
        state: AppointmentPrepEntry.stateReminded
      );
      final noon = DateTime(2026, 12, 9, 12);
      expect(appointmentEntryIsDue(generated, noon), isFalse);
      expect(appointmentEntryIsDue(reminded, noon), isFalse);
    });

    test('DST spring-forward: calendar construction (America/Denver)', () {
      // 2026-03-08 is the Denver spring-forward day (02:00 →
      // 03:00). The appointment is Mon 2026-03-09; the due start
      // is Sun 2026-03-08 09:00 local — a wall-clock instant
      // that exists only under calendar construction.
      final dst = entryFor('2026-03-09');
      expect(
        appointmentDueStart(DateTime(2026, 3, 9)),
        DateTime(2026, 3, 8, 9)
      );
      expect(appointmentEntryIsDue(dst, DateTime(2026, 3, 8, 8, 59)), isFalse);
      expect(appointmentEntryIsDue(dst, DateTime(2026, 3, 8, 9, 0)), isTrue);
      // The appointment day itself is a 23-hour day; its end is
      // still the next local midnight.
      expect(appointmentDueEnd(DateTime(2026, 3, 9)), DateTime(2026, 3, 10));
      expect(appointmentEntryIsDue(dst, DateTime(2026, 3, 9, 23, 30)), isTrue);
      expect(appointmentEntryIsDue(dst, DateTime(2026, 3, 10, 0, 0)), isFalse);
    });

    test('DST fall-back: calendar construction (America/Denver)', () {
      // 2026-11-01 is the Denver fall-back day (02:00 → 01:00,
      // a 25-hour day). Appointment Mon 2026-11-02.
      final dst = entryFor('2026-11-02');
      expect(
        appointmentDueStart(DateTime(2026, 11, 2)),
        DateTime(2026, 11, 1, 9)
      );
      expect(appointmentEntryIsDue(dst, DateTime(2026, 11, 1, 8, 59)), isFalse);
      expect(appointmentEntryIsDue(dst, DateTime(2026, 11, 1, 9, 0)), isTrue);
      expect(appointmentDueEnd(DateTime(2026, 11, 1)), DateTime(2026, 11, 2));
    });

    test('notification id is date-derived inside the 840000 block', () {
      final id = appointmentNotificationId(DateTime(2026, 12, 10));
      expect(id, inInclusiveRange(840000, 849999));
      expect(
        appointmentNotificationId(DateTime(2026, 12, 10)),
        id,
        reason: 're-arming the same day reuses the id'
      );
    });
  });

  group('pinned fuzzy name match (B6 matrix)', () {
    const canonical = 'Appointment';
    final cases = <(String, bool, String)>[
      ('Appointment', true, 'exact'),
      ('appointment', true, 'case'),
      ('  Appointment  ', true, 'surrounding space'),
      ('APPOINTMENT!', true, 'punctuation stripped'),
      ('Dr. Appointment', true, 'containment: candidate contains canonical'),
      (
        'Appointment with Dr. Lee',
        true,
        'containment: canonical inside candidate'
      ),
      ('Appointmen', true, 'edit distance 1 (deletion; also containment)'),
      ('appointnent', true, 'edit distance 1 (substitution)'),
      ('appointnont', true, 'edit distance 2 (two substitutions)'),
      ('appointnonz', false, 'edit distance 3'),
      ('Dentist', false, 'unrelated name'),
      ('Checkup', false, 'unrelated name, no containment'),
      ('', false, 'empty never matches')
    ];
    for (final (name, expected, why) in cases) {
      test('$why: "$name" vs canonical → $expected', () {
        expect(appointmentNamesMatch(name, canonical), expected);
        expect(
          appointmentNamesMatch(canonical, name),
          expected,
          reason: 'the rule is symmetric'
        );
      });
    }

    test('edit-distance rule requires both lengths >= 6', () {
      // 'vizit' vs 'visit': distance 1, but both lengths are 5 —
      // the edit rule must NOT fire.
      expect(appointmentNamesMatch('vizit', 'visit'), isFalse);
      // 'checkp' vs 'checkup': distance 1, lengths 6 and 7 — fires.
      expect(appointmentNamesMatch('checkp', 'checkup'), isTrue);
    });

    test('normalization collapses internal whitespace', () {
      expect(
        normalizeAppointmentName('My   Appointment\tNow'),
        'my appointment now'
      );
    });
  });

  group('migration (B7)', () {
    test('future legacy date → one entry, keys cleared, 770002 '
        'cancelled, Event linked', () async {
      final map = <String, String>{
        SettingsStore.reportAppointmentDateKey: '2026-12-20',
        SettingsStore.reportAppointmentTypeKey: 'training'
      };
      final store = AppointmentPrepStore(memStore(map));
      final cancelled = <int>[];
      final entries = await store.load(
        now: DateTime(2026, 12, 1, 12),
        linkEvent: (e) async => 'counter-9',
        cancelNotification: (id) async => cancelled.add(id)
      );
      expect(entries, hasLength(1));
      expect(entries.single.dateIso, '2026-12-20');
      expect(entries.single.identity.focusKey, 'training');
      expect(
        entries.single.identity.categoryIds,
        isEmpty,
        reason: 'empty ids so generation resolves the focus preset'
      );
      expect(entries.single.eventCounterId, 'counter-9');
      expect(entries.single.state, AppointmentPrepEntry.stateArmed);
      expect(map[SettingsStore.reportAppointmentDateKey], isNull);
      expect(map[SettingsStore.reportAppointmentTypeKey], isNull);
      expect(cancelled, [legacyAppointmentReminderId]);
      expect(
        map[SettingsStore.reportAppointmentsV1Key],
        isNotNull,
        reason: 'the migrated list is persisted'
      );
    });

    test('past legacy date → keys cleared, no entry', () async {
      final map = <String, String>{
        SettingsStore.reportAppointmentDateKey: '2026-11-01',
        SettingsStore.reportAppointmentTypeKey: 'health'
      };
      final store = AppointmentPrepStore(memStore(map));
      final cancelled = <int>[];
      final entries = await store.load(
        now: DateTime(2026, 12, 1, 12),
        cancelNotification: (id) async => cancelled.add(id)
      );
      expect(entries, isEmpty);
      expect(map[SettingsStore.reportAppointmentDateKey], isNull);
      expect(map[SettingsStore.reportAppointmentTypeKey], isNull);
      expect(cancelled, [legacyAppointmentReminderId]);
    });

    test('idempotent: second load is a no-op (no re-link, no '
        're-cancel)', () async {
      final map = <String, String>{
        SettingsStore.reportAppointmentDateKey: '2026-12-20'
      };
      final store = AppointmentPrepStore(memStore(map));
      var links = 0;
      final cancelled = <int>[];
      Future<String?> link(AppointmentPrepEntry e) async {
        links++;
        return 'c1';
      }

      final first = await store.load(
        now: DateTime(2026, 12, 1, 12),
        linkEvent: link,
        cancelNotification: (id) async => cancelled.add(id)
      );
      final second = await store.load(
        now: DateTime(2026, 12, 1, 13),
        linkEvent: link,
        cancelNotification: (id) async => cancelled.add(id)
      );
      expect(second, first);
      expect(links, 1);
      expect(cancelled, hasLength(1));
    });

    test('legacy date of TODAY migrates (today or later)', () async {
      final map = <String, String>{
        SettingsStore.reportAppointmentDateKey: '2026-12-01'
      };
      final store = AppointmentPrepStore(memStore(map));
      final entries = await store.load(now: DateTime(2026, 12, 1, 23, 59));
      expect(entries, hasLength(1));
      expect(entries.single.dateIso, '2026-12-01');
    });
  });

  group('prune (contract rule 7)', () {
    test('past entries drop at load + cancel their ids; today '
        'stays; Events untouched by construction', () async {
      final map = <String, String>{};
      final settings = memStore(map);
      final store = AppointmentPrepStore(settings);
      await store.save([
        entryFor('2026-11-30', id: 'past'),
        entryFor('2026-12-01', id: 'today'),
        entryFor('2026-12-05', id: 'future')
      ]);
      final cancelled = <int>[];
      final entries = await store.load(
        now: DateTime(2026, 12, 1, 8),
        cancelNotification: (id) async => cancelled.add(id)
      );
      expect(entries.map((e) => e.id), ['today', 'future']);
      expect(cancelled, [appointmentNotificationId(DateTime(2026, 11, 30))]);
      // The prune persisted.
      final reloaded = await store.load(now: DateTime(2026, 12, 1, 9));
      expect(reloaded.map((e) => e.id), ['today', 'future']);
    });
  });

  group('arm + re-pick (B2/B8)', () {
    test('picking a date persists an entry with no further taps', () async {
      final map = <String, String>{};
      final store = AppointmentPrepStore(memStore(map));
      final entries = await store.arm(
        day: DateTime(2026, 12, 10),
        identity: identity(),
        now: DateTime(2026, 12, 1, 12)
      );
      expect(entries, hasLength(1));
      expect(entries.single.dateIso, '2026-12-10');
      expect(entries.single.state, AppointmentPrepEntry.stateArmed);
      expect(map[SettingsStore.reportAppointmentsV1Key], isNotNull);
    });

    test('re-picking an armed day updates its identity snapshot; '
        'still one entry', () async {
      final map = <String, String>{};
      final store = AppointmentPrepStore(memStore(map));
      final now = DateTime(2026, 12, 1, 12);
      await store.arm(
        day: DateTime(2026, 12, 10),
        identity: identity(),
        now: now
      );
      final updated = ReportRequestIdentity(
        kind: 'standard',
        focusKey: 'training',
        last30Days: true,
        categoryIds: const ['3'],
        rangeAllTime: true
      );
      final entries = await store.arm(
        day: DateTime(2026, 12, 10),
        identity: updated,
        now: now.add(const Duration(hours: 1))
      );
      expect(entries, hasLength(1));
      expect(entries.single.identity.focusKey, 'training');
      expect(entries.single.identity.categoryIds, ['3']);
      expect(entries.single.identity.rangeAllTime, isTrue);
    });

    test('C2 ruling: re-pick of a generated entry re-arms it, '
        'updates its snapshot, still one entry for the day', () async {
      final map = <String, String>{};
      final store = AppointmentPrepStore(memStore(map));
      final now = DateTime(2026, 12, 1, 12);
      // Seed a terminal 'generated' entry for the day.
      await store.save([
        AppointmentPrepEntry(
          id: 'gen-1',
          dateIso: '2026-12-10',
          identity: identity(),
          eventCounterId: null,
          state: AppointmentPrepEntry.stateGenerated,
          generatedAtMs: 999,
          createdAtMs: 1000
        )
      ]);
      final updated = ReportRequestIdentity(
        kind: 'standard',
        focusKey: 'training',
        last30Days: true,
        categoryIds: const ['3']
      );
      final entries = await store.arm(
        day: DateTime(2026, 12, 10),
        identity: updated,
        now: now.add(const Duration(hours: 2))
      );
      expect(
        entries,
        hasLength(1),
        reason: 'still exactly one entry for the day'
      );
      expect(entries.single.id, 'gen-1');
      expect(entries.single.state, AppointmentPrepEntry.stateArmed);
      expect(entries.single.generatedAtMs, isNull);
      expect(entries.single.identity.focusKey, 'training');
      expect(entries.single.identity.categoryIds, ['3']);
    });

    test('remove deletes the entry and cancels its notification', () async {
      final map = <String, String>{};
      final store = AppointmentPrepStore(memStore(map));
      final now = DateTime(2026, 12, 1, 12);
      final armed = await store.arm(
        day: DateTime(2026, 12, 10),
        identity: identity(),
        now: now
      );
      final cancelled = <int>[];
      final after = await store.remove(
        armed.single.id,
        now: now,
        cancelNotification: (id) async => cancelled.add(id)
      );
      expect(after, isEmpty);
      expect(cancelled, [appointmentNotificationId(DateTime(2026, 12, 10))]);
    });
  });

  group('per-entry claim', () {
    test('contention: a fresh claim blocks a second acquire; '
        'release frees it', () async {
      final dir = await Directory.systemTemp.createTemp('prep_claim_');
      addTearDown(() => dir.delete(recursive: true));
      final claim = AppointmentPrepClaim.inDirectory(dir);
      // Real clock: claim staleness is judged on filesystem
      // mtimes, so a synthetic future `now` would read a fresh
      // claim as stale (production always passes DateTime.now()).
      final now = DateTime.now();
      final first = await claim.tryAcquire('entry-1', now);
      expect(first, isNotNull);
      expect(await claim.tryAcquire('entry-1', now), isNull);
      // A different entry is a different claim.
      expect(await claim.tryAcquire('entry-2', now), isNotNull);
      await first!.release();
      expect(await claim.tryAcquire('entry-1', now), isNotNull);
    });

    test('fail closed: claim infrastructure failure throws', () async {
      // A regular FILE where the claims directory must be.
      final blocker = File('${Directory.systemTemp.path}/prep_claim_blocker');
      await blocker.writeAsString('x');
      addTearDown(() => blocker.delete());
      final claim = AppointmentPrepClaim.inDirectory(Directory(blocker.path));
      expect(
        () => claim.tryAcquire('entry-1', DateTime(2026, 12, 9)),
        throwsA(isA<FileSystemException>())
      );
    });
  });

  group('Events link (B6)', () {
    final day = DateTime(2026, 12, 10);
    final entry = entryFor('2026-12-10');

    AppointmentEventLinker linkerFor(LinkFakeBackend backend) =>
        AppointmentEventLinker(
          backend: backend,
          settings: memStore(<String, String>{})
        );

    test('no counters → creates the canonical counter (autoUp '
        'true, local-midnight target, canonical name)', () async {
      final backend = LinkFakeBackend([]);
      final linkedId = await linkerFor(backend).link(entry);
      expect(linkedId, isNotNull);
      expect(backend.pushes, hasLength(1));
      expect(backend.counters, hasLength(1));
      final created = EventCounterItem.fromMap(backend.counters.single);
      expect(created.id, linkedId);
      expect(created.name, 'Appointment');
      expect(created.autoUp, isTrue);
      expect(
        created.targetDate,
        day.millisecondsSinceEpoch,
        reason: 'local-midnight ms of the appointment day'
      );
      expect(created.isActive, isTrue);
    });

    test('same-day fuzzy-match counter → links, creates nothing', () async {
      final backend = LinkFakeBackend([
        counterMap(id: 'existing-1', name: 'Dr. Appointment', day: day)
      ]);
      final linkedId = await linkerFor(backend).link(entry);
      expect(linkedId, 'existing-1');
      expect(
        backend.pushes,
        isEmpty,
        reason: 'a match creates nothing and pushes nothing'
      );
      expect(backend.counters, hasLength(1));
    });

    test('same name on a DIFFERENT day → no match, creates', () async {
      final backend = LinkFakeBackend([
        counterMap(
          id: 'other-day',
          name: 'Appointment',
          day: DateTime(2026, 12, 11)
        )
      ]);
      final linkedId = await linkerFor(backend).link(entry);
      expect(linkedId, isNot('other-day'));
      expect(backend.counters, hasLength(2));
    });

    test('non-active same-day fuzzy counter → no match, creates', () async {
      final backend = LinkFakeBackend([
        counterMap(
          id: 'archived-1',
          name: 'Appointment',
          day: day,
          isArchived: true
        ),
        counterMap(
          id: 'deleted-1',
          name: 'Appointment',
          day: day,
          deletedAt: 123456
        )
      ]);
      final linkedId = await linkerFor(backend).link(entry);
      expect(linkedId, isNot('archived-1'));
      expect(linkedId, isNot('deleted-1'));
      expect(backend.counters, hasLength(3));
    });

    test('unrelated same-day counter → no match, creates', () async {
      final backend = LinkFakeBackend([
        counterMap(id: 'dentist-1', name: 'Dentist', day: day)
      ]);
      final linkedId = await linkerFor(backend).link(entry);
      expect(linkedId, isNot('dentist-1'));
      expect(backend.counters, hasLength(2));
    });

    test('pull failure → link returns null, entry stays armable', () async {
      final backend = LinkFakeBackend([])..pullFails = true;
      expect(await linkerFor(backend).link(entry), isNull);
      expect(backend.pushes, isEmpty);
    });

    test('push failure → link returns null, nothing created', () async {
      final backend = LinkFakeBackend([])..pushOk = false;
      expect(await linkerFor(backend).link(entry), isNull);
      expect(backend.counters, isEmpty);
    });

    test('prep delete + prune leave profile counters '
        'byte-identical', () async {
      // Arm through the store with the real linker, then delete
      // and prune from prep: the profile blob the linker last
      // pushed must not change again.
      final backend = LinkFakeBackend([]);
      final settings = memStore(<String, String>{});
      final store = AppointmentPrepStore(settings);
      final linker = AppointmentEventLinker(
        backend: backend,
        settings: settings
      );
      final now = DateTime(2026, 12, 1, 12);
      final armed = await store.arm(
        day: day,
        identity: identity(),
        now: now,
        linkEvent: linker.link
      );
      expect(armed.single.eventCounterId, isNotNull);
      final blobAfterArm = jsonEncode(backend.counters);
      final pushesAfterArm = backend.pushes.length;

      await store.remove(armed.single.id, now: now);
      expect(
        jsonEncode(backend.counters),
        blobAfterArm,
        reason: 'prep delete never touches Events'
      );
      expect(backend.pushes, hasLength(pushesAfterArm));

      // Re-arm and let the day pass: the prune also leaves the
      // counters byte-identical.
      final rearmed = await store.arm(
        day: day,
        identity: identity(),
        now: now,
        linkEvent: linker.link
      );
      expect(
        rearmed.single.eventCounterId,
        armed.single.eventCounterId,
        reason: 're-arm links the same counter, creates nothing'
      );
      final blobAfterRearm = jsonEncode(backend.counters);
      await store.load(now: DateTime(2026, 12, 11, 8));
      expect(
        jsonEncode(backend.counters),
        blobAfterRearm,
        reason: 'day-pass prune never touches Events'
      );
    });
  });
}

// ── Events link fakes (B6) ─────────────────────────────────────

class LinkFakeBackend extends TabsBackend {
  LinkFakeBackend(this.counters) : super(sessionStore: FakeSessionStore());

  List<Map<String, dynamic>> counters;
  final List<Map<String, dynamic>> pushes = [];
  bool pushOk = true;
  bool pullFails = false;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async {
    if (pullFails) return null;
    return <String, dynamic>{
      'isUnlimited': true,
      'isAdmin': false,
      'profile': <String, dynamic>{'eventCounters': jsonEncode(counters)}
    };
  }

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    pushes.add(fields);
    if (pushOk) {
      counters = (jsonDecode(fields['eventCounters'] as String) as List)
          .cast<Map<String, dynamic>>();
    }
    return pushOk;
  }

  @override
  Future<String?> readEmail() async => 'owner@example.com';
}

Map<String, dynamic> counterMap({
  required String id,
  required String name,
  required DateTime day,
  bool isArchived = false,
  int? deletedAt
}) => {
  'id': id,
  'name': name,
  'targetDate': day.millisecondsSinceEpoch,
  'isUp': false,
  'autoUp': false,
  'isFavorite': false,
  'isArchived': isArchived,
  'deletedAt': ?deletedAt
};
