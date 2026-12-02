import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_prep.dart';
import 'package:tabs_lab/src/data/appointment_prep_background.dart';
import 'package:tabs_lab/src/data/appointment_prep_claim.dart';
import 'package:tabs_lab/src/data/appointment_prep_notification.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';

// Appointment Prep Automation (Package B) — coordinator tests
// (B4/B5): exactly-once generation under claim, contention,
// blocked paths, transient failure.

class FakePrepNotifier implements AppointmentPrepNotifier {
  final List<String> readyPosts = [];
  final List<String> fallbackPosts = [];
  final List<int> cancels = [];

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> showReady(AppointmentPrepEntry entry) async {
    readyPosts.add(entry.id);
    return true;
  }

  @override
  Future<bool> showFallbackReminder(AppointmentPrepEntry entry) async {
    fallbackPosts.add(entry.id);
    return true;
  }

  @override
  Future<void> cancel(int notificationId) async => cancels.add(notificationId);
}

AppointmentPrepEntry dueEntry({String id = 'e1'}) => AppointmentPrepEntry(
    id: id,
    dateIso: '2026-12-10',
    identity: const ReportRequestIdentity(
        kind: 'standard',
        focusKey: 'health',
        last30Days: false,
        categoryIds: []),
    eventCounterId: null,
    state: AppointmentPrepEntry.stateArmed,
    generatedAtMs: null,
    createdAtMs: 1000);

/// A coordinator over an in-memory list with counting seams.
class Harness {
  Harness(
      {List<AppointmentPrepEntry>? initial,
      this.entitled = true,
      this.generateResult = true,
      AppointmentPrepClaim? claim})
      : entries = [...?initial],
        claim = claim ?? AppointmentPrepClaim.permissive();

  List<AppointmentPrepEntry> entries;
  final bool entitled;
  final bool generateResult;
  final AppointmentPrepClaim claim;
  final FakePrepNotifier notifier = FakePrepNotifier();
  int generateCalls = 0;
  int entitlementCalls = 0;

  late final AppointmentPrepCoordinator coordinator =
      AppointmentPrepCoordinator(
          loadEntries: (now) async => [...entries],
          saveEntries: (next) async => entries = [...next],
          checkEntitled: () async {
            entitlementCalls++;
            return entitled;
          },
          generate: (entry, now) async {
            generateCalls++;
            return generateResult;
          },
          notifier: notifier,
          claim: claim);

  AppointmentPrepEntry get single => entries.single;
}

final dueNow = DateTime(2026, 12, 9, 12); // day-before noon: due.

void main() {
  group('B4: due + entitled + session', () {
    test(
        'generation invoked exactly once under claim, entry '
        'generated, ready posted once; second wake is a no-op', () async {
      final h = Harness(initial: [dueEntry()]);
      final outcome =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.generated);
      expect(h.generateCalls, 1);
      expect(h.single.state, AppointmentPrepEntry.stateGenerated);
      expect(h.single.generatedAtMs, dueNow.millisecondsSinceEpoch);
      expect(h.notifier.readyPosts, ['e1']);
      expect(h.notifier.fallbackPosts, isEmpty);

      // Second wake: the entry is terminal — no re-generation,
      // no re-post.
      final again =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(again.entries, isEmpty);
      expect(h.generateCalls, 1);
      expect(h.notifier.readyPosts, hasLength(1));
    });

    test('not yet due → nothing runs', () async {
      final h = Harness(initial: [dueEntry()]);
      final outcome = await h.coordinator
          .runDue(now: DateTime(2026, 12, 8, 12), sessionResolved: true);
      expect(outcome.entries, isEmpty);
      expect(h.generateCalls, 0);
      expect(h.entitlementCalls, 0,
          reason: 'entitlement is only resolved when something is due');
    });

    test(
        'claim contention (background vs catch-up) → single '
        'generation', () async {
      final dir = await Directory.systemTemp.createTemp('prep_coord_');
      addTearDown(() => dir.delete(recursive: true));
      final claim = AppointmentPrepClaim.inDirectory(dir);
      // Two coordinators (the two engines) over one shared list
      // and the same claim directory, run concurrently. Real
      // clock throughout: claim staleness is judged on
      // filesystem mtimes. The appointment is TODAY: its due
      // window opened yesterday at 09:00 local and runs
      // through the end of today, so the entry is due at
      // every time of day. (A tomorrow appointment is only
      // due from 09:00 today — before that it is correctly
      // NOT due, which made this test fail in the small
      // hours whenever the suite ran under a local TZ.)
      final realNow = DateTime.now();
      final today = DateTime(realNow.year, realNow.month, realNow.day);
      final sharedEntry = AppointmentPrepEntry(
          id: 'e1',
          dateIso: appointmentIsoDay(today),
          identity: dueEntry().identity,
          eventCounterId: null,
          state: AppointmentPrepEntry.stateArmed,
          generatedAtMs: null,
          createdAtMs: 1000);
      var shared = [sharedEntry];
      var genCalls = 0;
      final notifier = FakePrepNotifier();
      AppointmentPrepCoordinator build() => AppointmentPrepCoordinator(
          loadEntries: (now) async => [...shared],
          saveEntries: (next) async => shared = [...next],
          checkEntitled: () async => true,
          generate: (entry, now) async {
            genCalls++;
            // Hold the claim long enough for the other engine
            // to attempt its acquire.
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return true;
          },
          notifier: notifier,
          claim: claim);
      final results = await Future.wait([
        build().runDue(now: realNow, sessionResolved: true),
        build().runDue(now: realNow, sessionResolved: true)
      ]);
      expect(genCalls, 1, reason: 'exactly one generation across both engines');
      expect(notifier.readyPosts, hasLength(1));
      expect(shared.single.state, AppointmentPrepEntry.stateGenerated);
      final kinds = results.expand((r) => r.entries).map((e) => e.kind);
      expect(kinds, contains(AppointmentPrepRunKind.generated));
    });

    test(
        'claim infrastructure failure → fail closed, no '
        'generation, no post', () async {
      final blocker = File('${Directory.systemTemp.path}/prep_coord_blocker');
      await blocker.writeAsString('x');
      addTearDown(() => blocker.delete());
      final h = Harness(
          initial: [dueEntry()],
          claim: AppointmentPrepClaim.inDirectory(Directory(blocker.path)));
      final outcome =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.contended);
      expect(h.generateCalls, 0);
      expect(h.notifier.readyPosts, isEmpty);
      expect(h.notifier.fallbackPosts, isEmpty);
      expect(h.single.state, AppointmentPrepEntry.stateArmed);
    });

    test(
        'transient generation failure → entry stays armed and '
        'due; next wake retries', () async {
      var attempts = 0;
      final entries = [dueEntry()];
      final notifier = FakePrepNotifier();
      final coordinator = AppointmentPrepCoordinator(
          loadEntries: (now) async => [...entries],
          saveEntries: (next) async {
            entries
              ..clear()
              ..addAll(next);
          },
          checkEntitled: () async => true,
          generate: (entry, now) async {
            attempts++;
            return attempts >= 2; // fail once, then succeed
          },
          notifier: notifier,
          claim: AppointmentPrepClaim.permissive());
      final first =
          await coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(
          first.entries.single.kind, AppointmentPrepRunKind.generationFailed);
      expect(entries.single.state, AppointmentPrepEntry.stateArmed);
      expect(notifier.readyPosts, isEmpty);

      final second =
          await coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(second.entries.single.kind, AppointmentPrepRunKind.generated);
      expect(attempts, 2);
      expect(notifier.readyPosts, hasLength(1));
    });
  });

  group('B5: blocked paths', () {
    test(
        'not entitled → fallback posted once, state reminded, '
        'zero generation attempts afterward', () async {
      final h = Harness(initial: [dueEntry()], entitled: false);
      final outcome =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.reminded);
      expect(h.generateCalls, 0, reason: 'entitlement gates BEFORE generation');
      expect(h.notifier.fallbackPosts, ['e1']);
      expect(h.notifier.readyPosts, isEmpty);
      expect(h.single.state, AppointmentPrepEntry.stateReminded);

      // Later wakes: 'reminded' is terminal — nothing more.
      final again =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(again.entries, isEmpty);
      expect(h.notifier.fallbackPosts, hasLength(1));
      expect(h.generateCalls, 0);
    });

    test(
        'unresolvable session → fail closed: nothing posted, '
        'nothing generated, entry stays armed', () async {
      final h = Harness(initial: [dueEntry()]);
      final outcome =
          await h.coordinator.runDue(now: dueNow, sessionResolved: false);
      expect(
          outcome.entries.single.kind, AppointmentPrepRunKind.blockedNoSession);
      expect(h.generateCalls, 0);
      expect(h.entitlementCalls, 0);
      expect(h.notifier.readyPosts, isEmpty);
      expect(h.notifier.fallbackPosts, isEmpty);
      expect(h.single.state, AppointmentPrepEntry.stateArmed);
    });

    test(
        'entitlement check throwing reads as not entitled '
        '(fail closed)', () async {
      final entries = [dueEntry()];
      final notifier = FakePrepNotifier();
      var genCalls = 0;
      final coordinator = AppointmentPrepCoordinator(
          loadEntries: (now) async => [...entries],
          saveEntries: (next) async {
            entries
              ..clear()
              ..addAll(next);
          },
          checkEntitled: () async => throw StateError('pull failed'),
          generate: (entry, now) async {
            genCalls++;
            return true;
          },
          notifier: notifier,
          claim: AppointmentPrepClaim.permissive());
      final outcome =
          await coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.reminded);
      expect(genCalls, 0);
      expect(notifier.fallbackPosts, hasLength(1));
    });
  });

  group(
      'C1: fallback posts only in the day-before portion '
      '(coordinator ruling, Juno §2b)', () {
    test(
        'blocked entry, first run on appointment day → zero '
        'notification posts, state reminded', () async {
      final h = Harness(initial: [dueEntry()], entitled: false);
      final onDay = DateTime(2026, 12, 10, 9); // the appointment day itself.
      final outcome =
          await h.coordinator.runDue(now: onDay, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.reminded);
      expect(h.notifier.fallbackPosts, isEmpty,
          reason: 'on-day suppression: the Appointment tomorrow '
              'title would be false on the appointment day itself');
      expect(h.notifier.readyPosts, isEmpty);
      expect(h.generateCalls, 0);
      expect(h.single.state, AppointmentPrepEntry.stateReminded);
    });

    test(
        'blocked entry, run day-before → fallback posts exactly '
        'once', () async {
      final h = Harness(initial: [dueEntry()], entitled: false);
      final outcome =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(outcome.entries.single.kind, AppointmentPrepRunKind.reminded);
      expect(h.notifier.fallbackPosts, ['e1']);
      expect(h.notifier.readyPosts, isEmpty);
      expect(h.single.state, AppointmentPrepEntry.stateReminded);

      // Terminal: a later wake posts nothing more.
      final again =
          await h.coordinator.runDue(now: dueNow, sessionResolved: true);
      expect(again.entries, isEmpty);
      expect(h.notifier.fallbackPosts, hasLength(1));
    });
  });

  group('background runner session gate', () {
    test(
        'unresolvable session → runner aborts before the '
        'coordinator (owner-unverified)', () async {
      var coordinatorBuilt = false;
      final runner = AppointmentPrepBackgroundRunner(
          readSessionEmail: () async => null,
          warmHistoryStore: (email) async {},
          buildCoordinator: () async {
            coordinatorBuilt = true;
            throw StateError('must not be built');
          });
      final outcome = await runner.run();
      expect(outcome.skippedReason, 'owner-unverified');
      expect(coordinatorBuilt, isFalse);
    });
  });
}
