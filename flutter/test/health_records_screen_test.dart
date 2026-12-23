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
  Future<void> update(String id, HealthRecordDraft draft) async {
    writes++;
    rows[rows.indexWhere((r) => r.id == id)] = HealthRecord(
      id: id,
      event: draft,
    );
  }

  @override
  Future<void> delete(String id) async {
    writes++;
    rows.removeWhere((r) => r.id == id);
  }
}

HealthRecord _fixture() => HealthRecord(
  id: 'fixture-visit',
  event: HealthRecordDraft.completed(
    kind: HealthRecordKind.visit,
    localDate: '2025-01-02',
    confirmedCompleted: true,
  ),
);

Future<void> _open(WidgetTester t, _Repository repository) async {
  await t.pumpWidget(
    MaterialApp(home: HealthRecordsScreen(repository: repository)),
  );
  await t.pumpAndSettle();
}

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
    expect(find.text('Visit'), findsOneWidget);
    expect(
      t
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .onPressed,
      isNull,
    );
    expect(
      t.widget<IconButton>(find.byTooltip('Delete record')).onPressed,
      isNull,
    );
  });

  testWidgets('completed confirmation required and edit/delete via live repo', (
    t,
  ) async {
    final repo = _Repository()..rows.add(_fixture());
    await _open(t, repo);
    await t.tap(find.text('Visit'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Save completed event'));
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(
      find.text('Confirm this event actually took place.'),
      findsOneWidget,
    );
    expect(repo.writes, 0);
    await t.ensureVisible(find.text('This event actually took place'));
    await t.tap(find.text('This event actually took place'));
    await t.ensureVisible(find.text('Save completed event'));
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(repo.writes, 1);
    await t.tap(find.byTooltip('Delete record'));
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
    expect(find.text('Visit'), findsNothing);
    expect(find.text('Health records are unavailable.'), findsOneWidget);
  });
  testWidgets('create requires date and manual confirmation', (t) async {
    final repo = _Repository();
    await _open(t, repo);
    await t.tap(find.text('Add completed event'));
    await t.pumpAndSettle();
    await t.tap(find.text('Date (required)'));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('This event actually took place'));
    await t.tap(find.text('This event actually took place'));
    await t.ensureVisible(find.text('Save completed event'));
    await t.tap(find.text('Save completed event'));
    await t.pumpAndSettle();
    expect(repo.writes, 1);
    expect(repo.rows.single.event.durationMinutes, isNull);
    expect(repo.rows.single.event.minuteOfDay, isNull);
    expect(find.text('Visit'), findsOneWidget);
  });
}
