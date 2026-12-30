import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/features/tools/health_records_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

class _Repository extends HealthRecordsRepository {
  bool current = true;
  bool fail = false;
  bool cached = false;
  int writes = 0;
  Completer<HealthRecordsSnapshot>? delayed;
  final rows = <HealthRecord>[];
  @override
  bool get active => current;

  void invalidate() {
    current = false;
    notifyListeners();
  }

  @override
  Future<HealthRecordsSnapshot> read() async {
    if (fail) throw StateError('offline');
    if (delayed != null) return delayed!.future;
    return HealthRecordsSnapshot(
      records: rows,
      freshness: cached
          ? HealthRecordsFreshness.saved
          : HealthRecordsFreshness.live,
    );
  }

  @override
  Future<void> create(HealthRecordDraft draft) async {
    writes++;
    rows.add(HealthRecord(id: 'fixture-id', event: draft));
  }

  @override
  Future<void> update(HealthRecord record, HealthRecordDraft draft) async {
    writes++;
    rows[rows.indexWhere((r) => r.id == record.id)] = HealthRecord(
      id: record.id,
      event: draft,
    );
  }

  @override
  Future<void> delete(HealthRecord record) async {
    writes++;
    rows.removeWhere((r) => r.id == record.id);
  }

  ClinicalMcpGrant grant = const ClinicalMcpGrant(false, 0);
  @override
  Future<ClinicalMcpGrant> readGrant() async => grant;
  @override
  Future<ClinicalMcpGrant> setGrant(bool enabled) async =>
      grant = ClinicalMcpGrant(enabled, grant.version + 1);
}

HealthRecord _fixture() => HealthRecord(
  id: 'fixture-visit',
  event: HealthRecordDraft.completed(
    kind: HealthRecordKind.officeVisit,
    localDate: '2025-01-02',
    confirmedCompleted: true,
  ),
);

Future<void> _open(
  WidgetTester t,
  _Repository repository, {
  DateTime Function()? now,
}) async {
  await t.pumpWidget(
    MaterialApp(home: HealthRecordsScreen(repository: repository, now: now)),
  );
  await t.pumpAndSettle();
}

Future<void> _reveal(WidgetTester t, String label) async {
  final target = find.text(label);
  if (target.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      target,
      180,
      scrollable: find.byType(Scrollable).last,
    );
  } else {
    await t.ensureVisible(target);
  }
  await t.pumpAndSettle();
}

Finder get _deleteButton => find.byWidgetPredicate(
  (w) => w is IconButton && w.tooltip == 'Delete record',
);

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    PatternsCacheSession.debugInProcessLocks = true;
  });
  tearDown(() {
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.debugInProcessLocks = false;
  });

  testWidgets('actual Tools search pushes the optional full-screen route', (
    t,
  ) async {
    final repo = _Repository();
    final order = ToolOrderStore();
    order.debugSetIO(read: (_) async => null, write: (_, _) async {});
    await t.pumpWidget(
      MaterialApp(
        home: ToolsScreen(
          orderStore: order,
          liveLoader: () async => const {},
          membershipReader: () async => null,
          healthRecordsRepository: repo,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(const ValueKey('tools_search')),
      'Health Records',
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Health Records').last);
    await t.pumpAndSettle();
    expect(find.byType(HealthRecordsScreen), findsOneWidget);
    expect(find.text('No completed health records yet.'), findsOneWidget);
    expect(find.byType(BottomNavigationBar), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('offline means unavailable; cached data read only', (t) async {
    final repo = _Repository()..fail = true;
    await _open(t, repo);
    expect(find.text('Health records are unavailable.'), findsOneWidget);
    expect(find.text('No completed health records yet.'), findsNothing);
    repo.fail = false;
    repo.cached = true;
    repo.rows.add(_fixture());
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.textContaining('Showing saved records'), findsOneWidget);
    expect(find.text('Office visit'), findsOneWidget);
    expect(
      t
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .onPressed,
      isNull,
    );
    expect(t.widget<IconButton>(_deleteButton).onPressed, isNull);
  });

  testWidgets('completed confirmation required and edit/delete via live repo', (
    t,
  ) async {
    final repo = _Repository()..rows.add(_fixture());
    await _open(t, repo);
    await t.tap(find.text('Office visit'));
    await t.pumpAndSettle();
    await _reveal(t, 'Save completed event');
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(
      find.text('Confirm this event actually took place.'),
      findsOneWidget,
    );
    expect(repo.writes, 0);
    await _reveal(t, 'This event actually took place');
    await t.tap(find.text('This event actually took place'));
    await _reveal(t, 'Save completed event');
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(repo.writes, 1);
    await t.tap(_deleteButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(repo.writes, 2);
    expect(find.text('No completed health records yet.'), findsOneWidget);
  });

  testWidgets('late read after owner exit cannot paint departing record', (
    t,
  ) async {
    final repo = _Repository()..delayed = Completer<HealthRecordsSnapshot>();
    await t.pumpWidget(
      MaterialApp(home: HealthRecordsScreen(repository: repo)),
    );
    await t.pump();
    repo.invalidate();
    repo.delayed!.complete(
      HealthRecordsSnapshot(
        records: [_fixture()],
        freshness: HealthRecordsFreshness.live,
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Office visit'), findsNothing);
    expect(find.text('Health records are unavailable.'), findsOneWidget);
  });
  testWidgets('create requires date and manual confirmation', (t) async {
    final repo = _Repository();
    // UTC has rolled into Dec 30, but the default Denver civil day is Dec 29.
    await _open(t, repo, now: () => DateTime.utc(2026, 12, 30, 0, 44));
    await t.tap(find.text('Add completed event'));
    await t.pumpAndSettle();
    await t.tap(find.text('Date (required)'));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await _reveal(t, 'This event actually took place');
    await t.tap(find.text('This event actually took place'));
    await _reveal(t, 'Save completed event');
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(repo.writes, 1);
    expect(repo.rows.single.event.localDate, '2026-12-29');
    expect(repo.rows.single.event.durationMinutes, isNull);
    expect(repo.rows.single.event.startAt, isNull);
    expect(find.text('Office visit'), findsOneWidget);
  });
  testWidgets('grant is opt-in, confirmation and revoke use server result', (
    t,
  ) async {
    final repo = _Repository();
    await _open(t, repo);
    await t.ensureVisible(find.text('Share yearly counts with my AI'));
    await t.tap(find.text('Share yearly counts with my AI'));
    await t.pumpAndSettle();
    expect(repo.grant.enabled, isFalse);
    await t.tap(find.text('Allow counts'));
    await t.pumpAndSettle();
    expect(repo.grant.enabled, isTrue);
    await t.tap(find.text('Share yearly counts with my AI'));
    await t.pumpAndSettle();
    expect(repo.grant.enabled, isFalse);
  });
}
