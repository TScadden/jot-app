import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';
import 'package:tabs_lab/src/data/report_generation_service.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';

/// Opening-splash presentation hold (Dec 2, 2026): while the
/// opening is on screen, AppFlow holds the generation service's
/// presentation routing, and every trigger — a completion, a
/// journal-restore reveal, a notification tap, a page-presenter
/// registration — parks its outcome instead of presenting over
/// the opening. Releasing the hold replays the parked reveals
/// onto the Home screen. Nothing is dropped, and a completion
/// that arrives while the user watches the opening is never
/// diverted to a notification.
///
/// Harness mirrors report_survival_vc100129_test.dart: real
/// service, real journal over an in-memory map, counting
/// presenters standing in for the root/page presenters (the
/// service's arbitration is what is under test; the presenters'
/// own dialog plumbing is covered by the lifecycle tests).
class FakeNotifier implements ReportReadyNotifier {
  int shown = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showReportReady() async {
    shown++;
    return true;
  }
}

const testRequest = ReportRequestIdentity(
  kind: 'standard',
  focusKey: 'health',
  last30Days: false,
  categoryIds: ['1', '5'],
);

QuickLogEntry entry(String id, String catId) => QuickLogEntry(
    id: id,
    categoryId: catId,
    body: 'b$id',
    chips: '',
    manualText: '',
    timestamp: DateTime.now().millisecondsSinceEpoch);

ReportSnapshot snap() => ReportSnapshot(
      last30Days: false,
      generationTimestampMs: DateTime.now().millisecondsSinceEpoch,
      logEntries: [entry('1', '1')],
      categoriesMap: const {'1': 'Symptoms'},
    );

ReportGenerationService serviceOver(
  Map<String, String> mem, {
  Map<String, List<int>> files = const {},
  FakeNotifier? notifier,
}) =>
    ReportGenerationService(
      notifier: notifier ?? FakeNotifier(),
      journal: ReportGenerationJournal.inMemory(mem),
      artifactExists: (p) async => files.containsKey(p),
      artifactReader: (p) async => files[p]!,
    );

ReportJournalEntry readyEntry() => ReportJournalEntry(
      generationId: 'g1',
      startedAtMs: DateTime(2026, 11, 13, 1, 30).millisecondsSinceEpoch,
      updatedAtMs: DateTime(2026, 11, 13, 1, 37).millisecondsSinceEpoch,
      finishedAtMs: DateTime(2026, 11, 13, 1, 37).millisecondsSinceEpoch,
      request: testRequest,
      outcomeKind: JournalOutcomeKind.ready,
      savedPath: '/docs/a.pdf',
      fileName: 'a.pdf',
    );

Future<void> seedJournal(
    Map<String, String> mem, ReportJournalEntry e) async {
  await ReportGenerationJournal.inMemory(mem).write(e);
}

Future<ReportReady> readyRunner() async => ReportReady(
      snapshot: snap(),
      pdfBytes: const [1],
      fileName: 'r.pdf',
      savedPath: '/docs/r.pdf',
      isRawFallback: false,
    );

void main() {
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });

  group('opening-splash presentation hold', () {
    test('a completion while held presents nothing and posts no '
        'notification; the release presents it exactly once',
        () async {
      final notifier = FakeNotifier();
      final s = serviceOver(<String, String>{}, notifier: notifier);
      await s.restoreSettled;
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      s.setPresentationHeld(true);
      await s.start(
        ({required onStage, required isCancelled}) => readyRunner(),
        request: testRequest,
      );
      // Parked, not presented, not notified, not lost.
      expect(rootCalls, 0);
      expect(notifier.shown, 0);
      expect(s.pendingShare, isNotNull);
      s.setPresentationHeld(false);
      expect(rootCalls, 1);
      expect(notifier.shown, 0);
    });

    test('a completion with no hold presents immediately '
        '(no regression)', () async {
      final notifier = FakeNotifier();
      final s = serviceOver(<String, String>{}, notifier: notifier);
      await s.restoreSettled;
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      await s.start(
        ({required onStage, required isCancelled}) => readyRunner(),
        request: testRequest,
      );
      expect(rootCalls, 1);
      expect(notifier.shown, 0);
    });

    test('a journal-restored share revealed during the hold '
        'waits for the release', () async {
      final mem = <String, String>{};
      await seedJournal(mem, readyEntry());
      final s = serviceOver(mem, files: const {
        '/docs/a.pdf': [1, 2, 3],
      });
      // Set synchronously at construction: the restore cannot
      // have settled yet, exactly like AppFlow's initState.
      s.setPresentationHeld(true);
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      await s.restoreSettled;
      expect(s.pendingShare, isNotNull);
      expect(rootCalls, 0);
      s.setPresentationHeld(false);
      expect(rootCalls, 1);
    });

    test('a notification tap during the hold presents only '
        'after the release', () async {
      final mem = <String, String>{};
      await seedJournal(mem, readyEntry());
      final s = serviceOver(mem, files: const {
        '/docs/a.pdf': [1, 2, 3],
      });
      await s.restoreSettled;
      s.setPresentationHeld(true);
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      s.handleNotificationTap();
      // The tap path waits on the restore future before it can
      // present; let that microtask land.
      await Future<void>.delayed(Duration.zero);
      expect(rootCalls, 0);
      expect(s.pendingShare, isNotNull);
      s.setPresentationHeld(false);
      expect(rootCalls, 1);
    });

    test('a cold-start reveal with no hold is unchanged: '
        'presenter registration reveals the restored share',
        () async {
      final mem = <String, String>{};
      await seedJournal(mem, readyEntry());
      final s = serviceOver(mem, files: const {
        '/docs/a.pdf': [1, 2, 3],
      });
      await s.restoreSettled;
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      expect(rootCalls, 1);
    });

    test('a failure completing while held surfaces only after '
        'the release', () async {
      final s = serviceOver(<String, String>{});
      await s.restoreSettled;
      var shareCalls = 0;
      var failureCalls = 0;
      s.registerRootPresenter(() => shareCalls++,
          failurePresenter: () => failureCalls++);
      s.setPresentationHeld(true);
      await s.start(
        ({required onStage, required isCancelled}) async =>
            const ReportFailed('no connection',
                aiFailureReason: 'no connection'),
        request: testRequest,
      );
      expect(failureCalls, 0);
      expect(shareCalls, 0);
      expect(s.pendingFailure, isNotNull);
      s.setPresentationHeld(false);
      expect(failureCalls, 1);
    });

    test('a page-presenter registration reveal during the hold '
        'is deferred to the release', () async {
      final mem = <String, String>{};
      await seedJournal(mem, readyEntry());
      final s = serviceOver(mem, files: const {
        '/docs/a.pdf': [1, 2, 3],
      });
      await s.restoreSettled;
      s.setPresentationHeld(true);
      var pageCalls = 0;
      s.registerPagePresenter(() => pageCalls++);
      expect(pageCalls, 0);
      // The release replays through _presentShare, which prefers
      // the registered page presenter.
      s.setPresentationHeld(false);
      expect(pageCalls, 1);
    });

    test('a no-replay release (teardown) keeps the outcome '
        'parked for the next reveal opportunity', () async {
      final s = serviceOver(<String, String>{});
      await s.restoreSettled;
      var rootCalls = 0;
      s.registerRootPresenter(() => rootCalls++);
      s.setPresentationHeld(true);
      await s.start(
        ({required onStage, required isCancelled}) => readyRunner(),
        request: testRequest,
      );
      expect(rootCalls, 0);
      s.setPresentationHeld(false, replay: false);
      expect(rootCalls, 0);
      // Nothing was lost: the next foreground return reveals it.
      s.handleResumed();
      expect(rootCalls, 1);
    });
  });
}
