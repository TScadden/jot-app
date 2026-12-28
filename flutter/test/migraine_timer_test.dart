import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_notification.dart';
import 'package:tabs_lab/src/data/migraine_pressure.dart';
import 'package:tabs_lab/src/data/migraine_time_format.dart';
import 'package:tabs_lab/src/data/migraine_trends.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/migraine_block.dart';
import 'package:tabs_lab/src/features/home/guided_migraine_flow.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';

import 'package:tabs_lab/src/features/tools/tools_screen.dart';

import 'test_helpers.dart';

/// Migraine attack timer — production port (Juno ruling 2026-10-26).
/// Copy assertions use Juno's FINAL strings verbatim, including her
/// three §E worked examples as fixtures.

class MemoryStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

MigraineAttackStore storeWith(MemoryStore s) =>
    MigraineAttackStore.withStorage(
      read: s.read,
      write: s.write,
      delete: s.delete,
    );

class FakeMigraineNotifier implements MigraineNotifier {
  bool enabled;
  bool launch = false;
  final List<int> showCalls = [];
  int cancelCount = 0;
  FakeMigraineNotifier({this.enabled = true});

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> showAttack(int elapsedMin) async {
    if (!enabled) return false;
    showCalls.add(elapsedMin);
    return true;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }

  @override
  Future<bool> areNotificationsEnabled() async => enabled;

  @override
  Future<bool> launchMigrainePayload() async => launch;
}

class FakeTrendsGateway implements MigraineTrendsGateway {
  final List<QuickLogEntry> posted = [];
  bool postResult = true;
  String categoryId = '7';
  int nextId = 100;

  @override
  Future<bool> postEntry(QuickLogEntry entry) async {
    posted.add(entry);
    return postResult;
  }

  @override
  Future<String> resolveMigraineCategoryId() async => categoryId;

  @override
  Future<String> generateEntryId() async => '${nextId++}';

  @override
  Future<bool?> entryExists(String entryId) async => true;
}

class Harness {
  final MemoryStore mem = MemoryStore();
  late final MigraineAttackStore store = storeWith(mem);
  final FakeMigraineNotifier notifier = FakeMigraineNotifier();
  final FakeTrendsGateway gateway = FakeTrendsGateway();
  DateTime now = DateTime(2026, 10, 26, 9, 12);
  late final MigraineController controller = MigraineController(
    store: store,
    notifier: notifier,
    gateway: gateway,
    clock: () => now,
  );
}

MigraineAttack attackFixture({
  required DateTime start,
  required DateTime end,
  String aura = 'NONE',
  int pain = 0,
  String meds = '',
  int relief = 0,
}) =>
    MigraineAttack(
      id: start.millisecondsSinceEpoch,
      startTimestamp: start.millisecondsSinceEpoch,
      endTimestamp: end.millisecondsSinceEpoch,
      auraPhase: aura,
      painPeak: pain,
      medsTaken: meds,
      reliefRating: relief,
      updatedAt: end.millisecondsSinceEpoch,
    );

void main() {
  test('guided flow freezes elapsed time and writes one complete entry', () async {
    final h = Harness();
    await h.controller.initialize();
    expect(await h.controller.startGuidedAttack(pain: 7, autoTimer: true), isTrue);
    expect(h.notifier.showCalls, isNotEmpty);
    h.now = h.now.add(const Duration(minutes: 84));
    expect(await h.controller.finishGuidedTimer(), isTrue);
    expect(h.gateway.posted, isEmpty);
    h.now = h.now.add(const Duration(minutes: 20));
    expect(h.controller.elapsedMinutes(), 84);
    final completed = await Future.wait([
      h.controller.completeGuidedAttack(reliefScore: 0, medsTaken: ['Ibuprofen']),
      h.controller.completeGuidedAttack(reliefScore: 6, medsTaken: ['Other']),
    ]);
    expect(completed, [true, false]);
    await Future<void>.delayed(Duration.zero);
    expect(h.gateway.posted, hasLength(1));
    expect(h.gateway.posted.single.body, allOf(
        contains('1h 24m'), contains('Starting pain 7/10'), contains('Ibuprofen'),
        contains('Relief 0/10')));
    final saved = (await h.store.loadAll()).single;
    expect(saved.guidedReliefScore, 0);
    expect(saved.trendsEntryId, h.gateway.posted.single.id);
  });

  test('manual end uses tap time, survives reopen, and retries one id',
      () async {
    final h = Harness();
    await h.controller.initialize();
    final start = h.now;
    expect(await h.controller.startGuidedAttack(pain: 0, autoTimer: false), isTrue);
    h.now = h.now.add(const Duration(minutes: 110));
    await h.controller.onAppResumed();
    expect(h.controller.activeAttack?.guidedEndTimestamp, isNull);
    expect(await h.controller.finishGuidedTimer(), isTrue);
    expect(h.controller.activeAttack?.startTimestamp, start.millisecondsSinceEpoch);
    expect(h.controller.activeAttack?.guidedEndTimestamp, h.now.millisecondsSinceEpoch);
    expect(h.gateway.posted, isEmpty);
    expect(h.notifier.showCalls, isEmpty);
    h.gateway.postResult = false;
    final restored = MigraineController(store: h.store, notifier: h.notifier,
        gateway: h.gateway, clock: () => h.now);
    await restored.initialize();
    expect(restored.elapsedMinutes(), 110);
    expect(await restored.completeGuidedAttack(reliefScore: null, medsTaken: []), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(h.gateway.posted, hasLength(1));
    final first = h.gateway.posted.single;
    expect(first.body, allOf(contains('Starting pain 0/10'),
        contains('Meds: none taken.'), contains('Relief not rated.')));
    h.gateway.postResult = true;
    await restored.retryPendingTrends();
    expect(h.gateway.posted, hasLength(2));
    expect(h.gateway.posted.last.id, first.id);
    expect((await h.store.loadAll()).single.trendsEntryPending, isFalse);
    expect(h.notifier.showCalls, isEmpty);
    restored.dispose();
  });

  test('auto-end survives app restart and freezes at exactly 90 minutes',
      () async {
    final h = Harness();
    await h.controller.initialize();
    final start = h.now;
    expect(await h.controller.startGuidedAttack(pain: 5, autoTimer: true), isTrue);
    final deadline = start.add(const Duration(minutes: 90)).millisecondsSinceEpoch;
    expect((await h.store.loadActive())?.guidedAutoEndAtMs, deadline);
    h.now = start.add(const Duration(minutes: 89));
    await h.controller.onAppResumed();
    expect(h.controller.activeAttack?.guidedEndTimestamp, isNull);
    h.controller.dispose();

    h.now = start.add(const Duration(minutes: 103));
    final restored = MigraineController(store: h.store, notifier: h.notifier,
        gateway: h.gateway, clock: () => h.now);
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(restored.activeAttack?.guidedEndTimestamp, deadline);
    expect(restored.elapsedMinutes(), 90);
    expect(h.gateway.posted, isEmpty);
    expect((await h.store.loadActive())?.guidedEndTimestamp, deadline);
  });

  testWidgets('auto-end off still times from Lock in with no time pickers',
      (tester) async {
    final h = Harness();
    addTearDown(h.controller.dispose);
    await h.controller.initialize();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SingleChildScrollView(
        child: GuidedMigraineFlow(controller: h.controller),
      ),
    )));
    final toggle = find.byType(SwitchListTile);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Lock in & start'));
    await tester.tap(find.text('Lock in & start'));
    await tester.pumpAndSettle();
    final pain = find.text('Starting pain: 5/10');
    final label = tester.widget(pain);
    h.now = h.now.add(const Duration(seconds: 30));
    await h.controller.refreshNotification();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('00:00:30'), findsOneWidget);
    expect(tester.widget(pain), same(label));
    h.now = h.now.add(const Duration(minutes: 114, seconds: 30));
    await tester.ensureVisible(find.text('End attack'));
    await tester.tap(find.text('End attack'));
    await tester.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsNothing);
    expect(find.text('How much relief do you feel now?'), findsOneWidget);
    expect(h.controller.elapsedMinutes(), 115);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('dismissed finish sheet restores draft and logs only on Save',
      (tester) async {
    final h = Harness();
    addTearDown(h.controller.dispose);
    await h.controller.initialize();
    expect(await h.controller.startGuidedAttack(pain: 6, autoTimer: false), isTrue);
    h.now = h.now.add(const Duration(minutes: 31));
    expect(await h.controller.finishGuidedTimer(), isTrue);
    final frozenEnd = h.controller.activeAttack?.guidedEndTimestamp;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(
        builder: (context) => TextButton(
          onPressed: () => openGuidedMigraineFlow(
            context,
            controller: h.controller,
          ),
          child: const Text('Open migraine'),
        ),
      )),
    ));

    Future<void> open() async {
      await tester.tap(find.text('Open migraine'));
      await tester.pumpAndSettle();
    }

    Future<void> tapVisible(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await open();
    const reliefKey = ValueKey('guided_migraine_relief');
    final relief = find.byKey(reliefKey);
    await tester.ensureVisible(relief);
    await tester.pumpAndSettle();
    final box = tester.getRect(relief);
    await tester.tapAt(box.center + Offset(box.width / 4, 0));
    await tester.pumpAndSettle();
    final rating = tester.widget<Slider>(relief).value;
    expect(rating, greaterThan(5));
    await tapVisible(find.widgetWithText(FilterChip, 'Ibuprofen'));
    await tapVisible(find.widgetWithText(FilterChip, 'Other…'));
    final other = find.byType(TextField);
    await tester.ensureVisible(other);
    await tester.enterText(other, 'Test entry');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GuidedMigraineFlow), findsNothing);
    expect(h.gateway.posted, isEmpty);
    expect(h.controller.activeAttack?.guidedEndTimestamp, frozenEnd);

    await open();
    expect(tester.widget<Slider>(relief).value, rating);
    expect(find.text('Clear relief rating'), findsOneWidget);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Ibuprofen')).selected,
      isTrue,
    );
    expect(tester.widget<TextField>(other).controller?.text, 'Test entry');

    // A scrim dismiss also retains the fields, including explicit “None”.
    await tapVisible(find.widgetWithText(FilterChip, 'None'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(GuidedMigraineFlow), findsNothing);
    expect(h.gateway.posted, isEmpty);
    await open();
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'None')).selected,
      isTrue,
    );
    expect(find.byType(TextField), findsNothing);
    await tapVisible(find.text('Clear draft'));
    expect(find.text('Clear relief rating'), findsNothing);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'None')).selected,
      isFalse,
    );
    expect(h.gateway.posted, isEmpty);

    await tapVisible(find.text('Finish & log'));
    expect(h.gateway.posted, hasLength(1));
    expect(h.controller.guidedFinishDraft, isNull);
    expect((await h.store.loadAll()).single.endTimestamp, frozenEnd);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('old finish draft cannot cross owner even when attack ids repeat',
      () async {
    final h = Harness();
    addTearDown(h.controller.dispose);
    await h.store.clearIfOwnerMismatch('first@example.test');
    await h.controller.initialize();
    expect(await h.controller.startGuidedAttack(pain: 4, autoTimer: false), isTrue);
    expect(await h.controller.finishGuidedTimer(), isTrue);
    final oldScope = h.controller.guidedFinishDraftScope!;
    final draft = (
      reliefScore: 7,
      selectedMedications: <String>{'Ibuprofen'},
      none: false,
      includeOther: true,
      otherText: 'Former owner draft',
    );
    h.controller.updateGuidedFinishDraft(oldScope, draft);
    expect(h.controller.guidedFinishDraft?.reliefScore, 7);

    await h.store.clear();
    expect(h.controller.guidedFinishDraft, isNull);
    await h.store.clearIfOwnerMismatch('second@example.test');
    await h.controller.onAppResumed();
    expect(await h.controller.startGuidedAttack(pain: 3, autoTimer: false), isTrue);
    expect(await h.controller.finishGuidedTimer(), isTrue);
    expect(h.controller.guidedFinishDraftScope?.attackId, oldScope.attackId);
    expect(h.controller.guidedFinishDraftScope?.ownerRevision,
        isNot(oldScope.ownerRevision));
    h.controller.updateGuidedFinishDraft(oldScope, draft);
    expect(h.controller.guidedFinishDraft, isNull);
    expect(h.gateway.posted, isEmpty);
  });

  test('guided notification tap freezes and signals an end form, without writing',
      () async {
    final h = Harness();
    await h.controller.initialize();
    expect(await h.controller.startGuidedAttack(pain: 7, autoTimer: true), isTrue);
    h.now = h.now.add(const Duration(minutes: 33));
    final tapped = await h.controller.endFromNotificationTap();
    expect(tapped?.guidedEndTimestamp, h.now.millisecondsSinceEpoch);
    expect(h.controller.consumePendingDetails()?.id, tapped?.id);
    expect(h.controller.consumePendingDetails(), isNull);
    expect(h.gateway.posted, isEmpty);
  });

  testWidgets('More Tools opens the existing migraine timer and keeps it active',
      (tester) async {
    final h = Harness();
    await h.controller.initialize();
    final store = ToolOrderStore()..debugSetIO(
        read: (_) async => null, write: (_, _) async {});
    await tester.pumpWidget(MaterialApp(home: ToolsScreen(
        orderStore: store, liveLoader: () async => {}, migraineController: h.controller)));
    await tester.pumpAndSettle();
    final more = find.byKey(const ValueKey('tools_more_grid'));
    final tile = find.byKey(const ValueKey('tools_migraine_attack'));
    final scroll = find.descendant(
        of: find.byKey(const ValueKey('tools_scroll')), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(tile, 260, scrollable: scroll);
    expect(find.descendant(of: more, matching: tile), findsOneWidget);
    // scrollUntilVisible stops as soon as the tile is attached, which
    // can leave it part-way off the bottom edge of the test viewport;
    // bring it fully into view before tapping.
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lock in & start'));
    await tester.pumpAndSettle();
    expect(h.controller.isActive, isTrue);
    expect(find.text('End attack'), findsOneWidget);
    Navigator.of(tester.element(find.byType(GuidedMigraineFlow))).pop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('End attack'), findsOneWidget);
    expect(h.controller.isActive, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    h.controller.dispose();
  });

  testWidgets('Tools morphs the Wrapped slot and opens the running attack',
      (tester) async {
    final h = Harness();
    await h.controller.initialize();
    final store = ToolOrderStore()..debugSetIO(
        read: (_) async => null, write: (_, _) async {});
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: ToolsScreen(
        orderStore: store, liveLoader: () async => {},
        migraineController: h.controller)));
    await tester.pumpAndSettle();

    final slot = find.byKey(const ValueKey('tools_wrapped_entry'));
    final original = tester.getRect(slot);
    expect(find.text('Wrapped 2026'), findsOneWidget);
    expect(await h.controller.startGuidedAttack(pain: 5, autoTimer: false),
        isTrue);
    await tester.pump();
    expect(find.descendant(of: slot, matching: find.byType(AnimatedSwitcher)),
        findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Migraine in progress'), findsOneWidget);
    expect(find.text('0 MIN ELAPSED'), findsOneWidget);
    expect(tester.getRect(slot), original);

    h.now = h.now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.text('1 MIN ELAPSED'), findsOneWidget);
    await tester.tap(slot);
    await tester.pumpAndSettle();
    expect(find.text('End attack'), findsOneWidget);
    await tester.tap(find.text('End attack'));
    await tester.pumpAndSettle();
    expect(h.controller.activeAttack?.guidedEndTimestamp, isNotNull);
    Navigator.of(tester.element(find.byType(GuidedMigraineFlow))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Wrapped 2026'), findsOneWidget);
    expect(tester.getRect(slot), original);
    expect(h.gateway.posted, isEmpty);
    expect(find.byKey(const ValueKey('tools_migraine_attack')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    h.controller.dispose();
  });

  testWidgets('Tools restores Wrapped on auto-end with reduced motion',
      (tester) async {
    final h = Harness();
    await h.controller.initialize();
    final store = ToolOrderStore()..debugSetIO(
        read: (_) async => null, write: (_, _) async {});
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: ToolsScreen(
          orderStore: store, liveLoader: () async => {},
          migraineController: h.controller),
    ));
    await tester.pumpAndSettle();
    final slot = find.byKey(const ValueKey('tools_wrapped_entry'));
    expect(await h.controller.startGuidedAttack(pain: 5, autoTimer: true),
        isTrue);
    await tester.pump();
    expect(find.text('Migraine in progress'), findsOneWidget);
    expect(find.descendant(of: slot, matching: find.byType(AnimatedSwitcher)),
        findsNothing);
    h.now = h.now.add(const Duration(minutes: 90));
    await tester.pump(const Duration(minutes: 90));
    await tester.pumpAndSettle();
    expect(find.text('Wrapped 2026'), findsOneWidget);
    expect(h.controller.activeAttack?.guidedEndTimestamp, isNotNull);
    expect(h.gateway.posted, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    h.controller.dispose();
  });

  testWidgets('removing active Tools cancels the elapsed display timer',
      (tester) async {
    final h = Harness();
    await h.controller.initialize();
    final store = ToolOrderStore()..debugSetIO(
        read: (_) async => null, write: (_, _) async {});
    expect(await h.controller.startGuidedAttack(pain: 5, autoTimer: false),
        isTrue);
    await tester.pumpWidget(MaterialApp(home: ToolsScreen(
        orderStore: store, liveLoader: () async => {},
        migraineController: h.controller)));
    await tester.pumpAndSettle();
    expect(find.text('Migraine in progress'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(await h.controller.finishGuidedTimer(), isTrue);
    h.controller.dispose();
  });

  testWidgets('a hosted summary block can hide the idle starter', (tester) async {
    final h = Harness();
    await h.controller.initialize();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: MigraineBlock(controller: h.controller, showIdleStart: false))));
    expect(find.text('Start attack'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    h.controller.dispose();
  });

  // Oct 26, 2026 perf package: the sync-pull cache is STATIC and
  // session-keyed, and the gateway cases below reuse the token 'tok'
  // — reset between cases so each starts from a clean shared cache.
  setUp(TabsBackend.debugResetSharedCaches);
  group('formatElapsedDuration (Lab port)', () {
    test('under 60 minutes', () {
      expect(formatElapsedDuration(0), '0 min');
      expect(formatElapsedDuration(45), '45 min');
      expect(formatElapsedDuration(59), '59 min');
    });
    test('at/over 60 minutes', () {
      expect(formatElapsedDuration(60), '1h 0m');
      expect(formatElapsedDuration(135), '2h 15m');
    });
  });

  group('formatAttackTimestamp (Lab port)', () {
    test('Juno example shape', () {
      final ms = DateTime(2026, 10, 26, 11, 27).millisecondsSinceEpoch;
      expect(formatAttackTimestamp(ms), 'Oct 26, 11:27 AM');
    });
    test('midnight and noon', () {
      expect(
        formatAttackTimestamp(
            DateTime(2026, 1, 5, 0, 5).millisecondsSinceEpoch),
        'Jan 5, 12:05 AM',
      );
      expect(
        formatAttackTimestamp(
            DateTime(2026, 12, 25, 12, 0).millisecondsSinceEpoch),
        'Dec 25, 12:00 PM',
      );
    });
  });

  group('Juno §E worked examples (verbatim fixtures)', () {
    test('example 1 — full', () {
      final attack = attackFixture(
        start: DateTime(2026, 10, 26, 9, 12),
        end: DateTime(2026, 10, 26, 11, 27),
        aura: 'VISUAL',
        pain: 8,
        meds: 'sumatriptan',
        relief: 4,
      );
      final entry =
          buildMigraineTrendsEntry(attack, entryId: '42', categoryId: '1');
      expect(
        entry.body,
        'Migraine attack — 2h 15m. Aura: visual. Peak pain 8/10. '
        'Meds: sumatriptan. Relief 4/5. Started Oct 26, 9:12 AM.',
      );
      expect(entry.manualText, 'Ended Oct 26, 11:27 AM');
      expect(entry.timestamp, attack.startTimestamp);
      expect(entry.chips, '["Migraine attack"]');
      expect(entry.id, '42');
      expect(entry.categoryId, '1');
    });

    test('example 2 — dismissed form (relief unset)', () {
      final attack = attackFixture(
        start: DateTime(2026, 10, 26, 9, 12),
        end: DateTime(2026, 10, 26, 9, 57),
        pain: 6,
      );
      expect(
        buildMigraineTrendsBody(attack),
        'Migraine attack — 45 min. Peak pain 6/10. Meds: no meds logged. '
        'Relief not rated. Started Oct 26, 9:12 AM.',
      );
    });

    test('example 3 — pain never touched', () {
      final attack = attackFixture(
        start: DateTime(2026, 10, 26, 9, 12),
        end: DateTime(2026, 10, 26, 9, 24),
      );
      expect(
        buildMigraineTrendsBody(attack),
        'Migraine attack — 12 min. Peak pain not logged. '
        'Meds: no meds logged. Relief not rated. Started Oct 26, 9:12 AM.',
      );
    });
  });

  group('pressure lookup (Lab FL-005 port)', () {
    String bodyWith(int n, double first) => jsonEncode({
          'hourly': {
            'surface_pressure': [first, ...List.filled(n - 1, 1000.0)],
          },
        });

    test('≥12 values → first value', () async {
      final v = await fetchPressureHpa(
        lat: 40.0,
        lon: -111.0,
        httpGet: (_) async => bodyWith(24, 1013.25),
      );
      expect(v, 1013.25);
    });

    test('<12 values → not captured', () async {
      final v = await fetchPressureHpa(
        lat: 40.0,
        lon: -111.0,
        httpGet: (_) async => bodyWith(5, 1013.25),
      );
      expect(v, 0.0);
    });

    test('any failure → 0.0', () async {
      final v = await fetchPressureHpa(
        lat: 40.0,
        lon: -111.0,
        httpGet: (_) async => throw Exception('offline'),
      );
      expect(v, 0.0);
    });

    test('zero first value → not captured (zero-value rule)', () async {
      final v = await fetchPressureHpa(
        lat: 40.0,
        lon: -111.0,
        httpGet: (_) async => bodyWith(24, 0.0),
      );
      expect(v, 0.0);
    });
  });

  group('notification content guard (Juno condition 1)', () {
    test('title/body/channel are exactly Juno §B, no health details', () {
      expect(LocalMigraineNotifier.notificationId, 7303);
      expect(LocalMigraineNotifier.channelName, 'Migraine attack');
      expect(
        LocalMigraineNotifier.channelDescription,
        'Shows while a migraine attack is being timed. '
        'Tap the notification to end the attack.',
      );
      expect(LocalMigraineNotifier.title, 'Migraine attack in progress');
      expect(LocalMigraineNotifier.bodyForElapsed(45),
          '45 min so far. Tap to end the attack.');
      expect(LocalMigraineNotifier.bodyForElapsed(135),
          '2h 15m so far. Tap to end the attack.');
      final surfaces = [
        LocalMigraineNotifier.title,
        LocalMigraineNotifier.bodyForElapsed(45),
        LocalMigraineNotifier.channelName,
        LocalMigraineNotifier.channelDescription,
      ].join(' ').toLowerCase();
      for (final banned in [
        'pain',
        'sumatriptan',
        'aura',
        'hpa',
        'relief',
        'pressure',
        'meds',
      ]) {
        expect(surfaces, isNot(contains(banned)),
            reason: 'notification surface must not contain "$banned"');
      }
      expect(LocalMigraineNotifier.isMigrainePayload('migraine_attack'),
          isTrue);
      expect(LocalMigraineNotifier.isMigrainePayload('2026-10-26'), isFalse);
      expect(LocalMigraineNotifier.isMigrainePayload(null), isFalse);
    });
  });

  group('controller — tap-end + form save (one entry per attack)', () {
    test('tap ends at tap time; form save updates the SAME entry',
        () async {
      final h = Harness();
      await h.controller.initialize();
      expect(await h.controller.startAttack(), isTrue);
      await h.controller
          .updateActive(auraPhase: 'VISUAL', painPeak: 8, medsTaken: '');
      h.now = DateTime(2026, 10, 26, 11, 27);
      final tapMs = h.now.millisecondsSinceEpoch;
      final ended = await h.controller.endFromNotificationTap(tapMs: tapMs);
      expect(ended, isNotNull);
      expect(ended!.endTimestamp, tapMs);
      expect(h.controller.isActive, isFalse);
      expect(h.notifier.cancelCount, greaterThan(0));
      expect(h.gateway.posted, hasLength(1));
      final first = h.gateway.posted.single;
      expect(first.id, '100');
      expect(first.categoryId, '7');
      expect(first.body, contains('Relief not rated.'));
      expect(h.controller.hasPendingDetails, isTrue);

      // Form save: relief selected now; same entry id, updated body.
      final consumed = h.controller.consumePendingDetails();
      expect(consumed, isNotNull);
      expect(h.controller.consumePendingDetails(), isNull,
          reason: 'one-shot signal is consumed exactly once');
      final ok = await h.controller.saveDetails(
        attackId: ended.id,
        reliefRating: 4,
        medsTaken: 'sumatriptan',
        auraPhase: 'VISUAL',
      );
      expect(ok, isTrue);
      expect(h.gateway.posted, hasLength(2));
      final updated = h.gateway.posted.last;
      expect(updated.id, first.id, reason: 'never a second entry');
      expect(
        updated.body,
        'Migraine attack — 2h 15m. Aura: visual. Peak pain 8/10. '
        'Meds: sumatriptan. Relief 4/5. Started Oct 26, 9:12 AM.',
      );
      final stored = await h.store.loadById(ended.id);
      expect(stored!.trendsEntryId, '100');
      expect(stored.trendsEntryPending, isFalse);
      expect(stored.reliefRating, 4);
    });

    test('tap-end idempotence: second/stale tap is a no-op', () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      h.now = DateTime(2026, 10, 26, 9, 57);
      final tapMs = h.now.millisecondsSinceEpoch;
      final ended = await h.controller.endFromNotificationTap(tapMs: tapMs);
      expect(ended!.endTimestamp, tapMs);
      // Second tap: no second end, no second entry, no new signal.
      h.controller.consumePendingDetails();
      final again = await h.controller.endFromNotificationTap(
          tapMs: tapMs + 60000);
      expect(again, isNull);
      expect(h.gateway.posted, hasLength(1));
      expect(h.controller.hasPendingDetails, isFalse);
      final stored = await h.store.loadById(ended.id);
      expect(stored!.endTimestamp, tapMs);
    });

    test('tap with no active attack is a plain app open', () async {
      final h = Harness();
      await h.controller.initialize();
      final result = await h.controller.endFromNotificationTap();
      expect(result, isNull);
      expect(h.gateway.posted, isEmpty);
      expect(h.controller.hasPendingDetails, isFalse);
      expect(h.controller.startError, isNull);
    });
  });

  group('controller — restart survival', () {
    test('persisted active attack reloads; elapsed from stored start',
        () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      final startMs = h.now.millisecondsSinceEpoch;

      // New controller over the same store (app restart).
      final h2 = Harness();
      final c2 = MigraineController(
        store: h.store,
        notifier: h2.notifier,
        gateway: h2.gateway,
        clock: () => h2.now,
      );
      h2.now = DateTime(2026, 10, 26, 9, 57);
      await c2.initialize();
      expect(c2.isActive, isTrue);
      expect(c2.activeAttack!.startTimestamp, startMs);
      expect(c2.elapsedMinutes(), 45);
      // Notification re-posted on reconcile (permission allows).
      expect(h2.notifier.showCalls, [45]);
    });

    test('no active attack on start → stale 7303 cancelled', () async {
      final h = Harness();
      await h.controller.initialize();
      expect(h.notifier.cancelCount, greaterThan(0));
    });
  });

  group('controller — notification denied', () {
    test('attack runs, note-line condition met, end still works',
        () async {
      final h = Harness();
      h.notifier.enabled = false;
      await h.controller.initialize();
      expect(await h.controller.startAttack(), isTrue);
      expect(h.controller.isActive, isTrue);
      expect(h.controller.notificationPosted, isFalse,
          reason: 'drives the Juno §F note line in the block');
      expect(h.controller.startError, isNull);
      // The MigraineNotifier surface has no permission-request
      // method at all — start can never prompt (Juno §F).
      final ok = await h.controller
          .endWithReliefDialog(reliefRating: 2, finalPainPeak: 6);
      expect(ok, isTrue);
      expect(h.controller.isActive, isFalse);
      expect(h.gateway.posted, hasLength(1));
      expect(h.gateway.posted.single.body, contains('Relief 2/5.'));
    });
  });

  group('controller — start failure + pending Trends retry', () {
    test('store write failure shows Juno §F start line', () async {
      final failing = MigraineAttackStore.withStorage(
        read: (_) async => null,
        write: (_, _) async => throw StateError('disk full'),
        delete: (_) async {},
      );
      final h = Harness();
      final c = MigraineController(
        store: failing,
        notifier: h.notifier,
        gateway: h.gateway,
        clock: () => h.now,
      );
      expect(await c.startAttack(), isFalse);
      expect(c.startError,
          'Could not start the attack log. Please try again.');
      expect(c.isActive, isFalse);
    });

    test('offline end sets pending; retry lands the same entry once',
        () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      h.gateway.postResult = false;
      h.now = DateTime(2026, 10, 26, 9, 57);
      await h.controller.endWithReliefDialog(reliefRating: 3);
      var stored = (await h.store.loadAll()).single;
      expect(stored.trendsEntryPending, isTrue);
      expect(stored.trendsEntryId, '100');
      expect(h.gateway.posted, hasLength(1));

      h.gateway.postResult = true;
      await h.controller.retryPendingTrends();
      stored = (await h.store.loadAll()).single;
      expect(stored.trendsEntryPending, isFalse);
      expect(h.gateway.posted, hasLength(2));
      expect(h.gateway.posted.last.id, '100',
          reason: 'retry upserts the same entry id');
    });

    test(
        'form save failure returns false (form stays open, §F); '
        'retry re-saves details only', () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      h.now = DateTime(2026, 10, 26, 9, 57);
      final ended =
          await h.controller.endFromNotificationTap(tapMs: h.now.millisecondsSinceEpoch);
      h.gateway.postResult = false;
      final ok = await h.controller
          .saveDetails(attackId: ended!.id, reliefRating: 5);
      expect(ok, isFalse,
          reason: 'form stays open with the §F line; retry re-saves');
      // Retry succeeds and updates the same entry.
      h.gateway.postResult = true;
      final retry = await h.controller
          .saveDetails(attackId: ended.id, reliefRating: 5);
      expect(retry, isTrue);
      expect(h.gateway.posted.last.id, h.gateway.posted.first.id);
      expect(h.gateway.posted.last.body, contains('Relief 5/5.'));
    });

    test('dialog path raises no form signal', () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      await h.controller.endWithReliefDialog(reliefRating: 4);
      expect(h.controller.hasPendingDetails, isFalse);
      expect(h.gateway.posted.single.body, contains('Relief 4/5.'));
    });

    test('notification elapsed refresh on tick', () async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      expect(h.notifier.showCalls, [0]);
      h.now = DateTime(2026, 10, 26, 9, 42);
      await h.controller.refreshNotification();
      expect(h.notifier.showCalls.last, 30);
    });
  });

  group('BackendMigraineTrendsGateway', () {
    TabsBackend backendFor(MockClient client) {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      return TabsBackend(client: client, sessionStore: session);
    }

    test('category chain: Symptoms by name when no founder category, '
        'fallback 1', () async {
      final byName = BackendMigraineTrendsGateway(backendFor(MockClient(
        (_) async => http.Response(
          jsonEncode({
            'entries': <dynamic>[],
            'categories': [
              {'id': 9, 'name': 'Symptoms'},
              {'id': 1, 'name': 'Other'},
            ],
            'profile': <String, dynamic>{},
          }),
          200,
        ),
      )));
      expect(await byName.resolveMigraineCategoryId(), '9');

      // Second server body under the same token within this case:
      // drop the shared pull cache so the fallback body is read.
      TabsBackend.debugResetSharedCaches();
      final byFallback = BackendMigraineTrendsGateway(backendFor(
          MockClient(
        (_) async => http.Response(
          jsonEncode({
            'entries': <dynamic>[],
            'categories': [
              {'id': 1, 'name': 'Other'},
            ],
            'profile': <String, dynamic>{},
          }),
          200,
        ),
      )));
      expect(await byFallback.resolveMigraineCategoryId(), '1');
    });

    test('entry id is a fresh random v4 UUID (GAP-18; was the '
        'Quick Log max+1 convention)', () async {
      final gateway = BackendMigraineTrendsGateway(backendFor(MockClient(
        (_) async => http.Response(
          jsonEncode({
            'entries': [
              {'id': 3, 'categoryId': 1, 'body': '', 'chips': '[]', 'manualText': '', 'timestamp': 1},
              {'id': 41, 'categoryId': 1, 'body': '', 'chips': '[]', 'manualText': '', 'timestamp': 2},
            ],
            'categories': <dynamic>[],
            'profile': <String, dynamic>{},
          }),
          200,
        ),
      )));
      final generated = await gateway.generateEntryId();
      expect(isUuidV4(generated), isTrue);
      // And a second allocation differs — no shared counter.
      expect(await gateway.generateEntryId(), isNot(generated));
    });
  });

  group('relief dialog (widget)', () {
    Future<Harness> activeHarness(WidgetTester tester) async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      return h;
    }

    testWidgets('Back leaves the attack running; Save ends with relief',
        (tester) async {
      final h = await activeHarness(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: MigraineBlock(controller: h.controller))),
      ));
      await tester.pumpAndSettle();
      expect(find.text('End attack'), findsOneWidget);
      expect(find.text('Notifications are off. End the attack here '
          'when it passes.'), findsNothing);

      await tester.tap(find.text('End attack'));
      await tester.pumpAndSettle();
      expect(find.text('Relief rating'), findsOneWidget);
      expect(find.text('How much relief do you feel now?'), findsOneWidget);

      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(h.controller.isActive, isTrue,
          reason: 'Back never ends an attack (Juno §A)');
      expect(h.gateway.posted, isEmpty);

      await tester.tap(find.text('End attack'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(h.controller.isActive, isFalse);
      expect(h.gateway.posted, hasLength(1));
      expect(h.gateway.posted.single.body, contains('Relief 3/5.'),
          reason: 'dialog default relief is 3 (Lab behavior)');
      expect(h.controller.hasPendingDetails, isFalse,
          reason: 'no details form on the dialog path');
    });

    testWidgets('note line shows only when no notification is posted',
        (tester) async {
      final h = Harness();
      h.notifier.enabled = false;
      await h.controller.initialize();
      await h.controller.startAttack();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: MigraineBlock(controller: h.controller))),
      ));
      await tester.pumpAndSettle();
      expect(
        find.text('Notifications are off. End the attack here when '
            'it passes.'),
        findsOneWidget,
      );
    });
  });

  group('details form (widget, Juno §C)', () {
    Future<({Harness h, MigraineAttack ended})> endedHarness() async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      await h.controller.updateActive(painPeak: 6, medsTaken: '');
      h.now = DateTime(2026, 10, 26, 9, 57);
      final ended = await h.controller
          .endFromNotificationTap(tapMs: h.now.millisecondsSinceEpoch);
      h.controller.consumePendingDetails();
      return (h: h, ended: ended!);
    }

    Future<void> pumpForm(
        WidgetTester tester, Harness h, MigraineAttack ended) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showMigraineDetailsForm(context,
                  controller: h.controller, attack: ended),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack ended'), findsOneWidget);
    }

    testWidgets(
        'relief unselected initially; save without relief → not rated; '
        'prefilled pain commits untouched', (tester) async {
      final s = await endedHarness();
      await pumpForm(tester, s.h, s.ended);
      expect(
        find.text('You ended this attack at Oct 26, 9:57 AM when you '
            'tapped the notification. Add the details below to finish '
            'the record.'),
        findsOneWidget,
      );
      expect(
        find.text('If you leave without saving, the attack stays '
            'ended and relief stays unset.'),
        findsOneWidget,
      );
      final options = tester
          .widgetList<ReliefOption>(
              find.descendant(
                  of: find.byType(MigraineDetailsForm),
                  matching: find.byType(ReliefOption)))
          .toList();
      expect(options, hasLength(5));
      expect(options.every((o) => !o.selected), isTrue,
          reason: 'Condition 2: NOTHING pre-selected in the form');
      expect(find.text('Peak pain: 6 / 10'), findsOneWidget);

      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack ended'), findsNothing);
      expect(s.h.gateway.posted, hasLength(2));
      final updated = s.h.gateway.posted.last;
      expect(updated.id, s.h.gateway.posted.first.id);
      expect(updated.body, contains('Relief not rated.'));
      expect(updated.body, contains('Peak pain 6/10.'),
          reason: 'prefilled pain commits without a slider touch');
    });

    testWidgets('unprefilled pain untouched → not logged', (tester) async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      h.now = DateTime(2026, 10, 26, 9, 24);
      final ended = await h.controller
          .endFromNotificationTap(tapMs: h.now.millisecondsSinceEpoch);
      await pumpForm(tester, h, ended!);
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(h.gateway.posted.last.body,
          contains('Peak pain not logged.'));
    });

    testWidgets('dismiss discards edits; entry stays as written at end',
        (tester) async {
      final s = await endedHarness();
      await pumpForm(tester, s.h, s.ended);
      await tester.enterText(
          find.descendant(
              of: find.byType(MigraineDetailsForm),
              matching: find.byType(TextField)),
          'rizatriptan');
      await tester.ensureVisible(find.text('Not now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack ended'), findsNothing);
      expect(s.h.gateway.posted, hasLength(1),
          reason: 'dismiss posts nothing');
      final stored = await s.h.store.loadById(s.ended.id);
      expect(stored!.medsTaken, '');
      expect(stored.reliefRating, 0);
    });

    testWidgets('selecting relief commits it on save', (tester) async {
      final s = await endedHarness();
      await pumpForm(tester, s.h, s.ended);
      await tester.ensureVisible(find.descendant(
          of: find.byType(MigraineDetailsForm), matching: find.text('4')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(MigraineDetailsForm), matching: find.text('4')));
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(s.h.gateway.posted.last.body, contains('Relief 4/5.'));
    });
  });

  group('collapsed header (widget, Juno §D)', () {
    setUp(() {
      final mem = <String, String>{};
      HealthHistoryStore.instance.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      HealthHistoryStore.instance.debugReset();
    });

    testWidgets(
        'subtitle replaced while active, plan subtitle restored after end',
        (tester) async {
      final h = Harness();
      await h.controller.initialize();
      await h.controller.startAttack();
      h.now = DateTime(2026, 10, 26, 9, 57);

      final planMem = MemoryStore();
      final cacheMem = MemoryStore();
      final planStore = TodayPlanStore.testInstance();
      planStore.debugSetStore(
          read: planMem.read, write: planMem.write, delete: planMem.delete);
      final cache = TodaySummaryCache.testInstance();
      cache.debugSetStore(
          read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <dynamic>[],
              'categories': <dynamic>[],
              'profile': <String, dynamic>{},
            }),
            200,
          );
        }
        if (request.url.path == '/api/habits') {
          return http.Response(jsonEncode({'habits': <dynamic>[]}), 200);
        }
        return http.Response('{}', 404);
      });

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TodaySummaryCard(
              backend: TabsBackend(client: client, sessionStore: session),
              healthConnectService: _FakeHc(),
              planStore: planStore,
              summaryCache: cache,
              sessionStore: session,
              migraineController: h.controller,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack · 45 min'), findsOneWidget,
          reason: 'header subtitle REPLACED while the attack runs');

      final header = find.ancestor(
        of: find.text('Migraine attack · 45 min'),
        matching: find.byType(InkWell),
      ).first;
      final cardButton = tester.widget(header);
      h.now = h.now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack · 46 min'), findsOneWidget);
      expect(tester.widget(find.ancestor(
        of: find.text('Migraine attack · 46 min'),
        matching: find.byType(InkWell),
      ).first), same(cardButton));

      await h.controller.endWithReliefDialog(reliefRating: 3);
      await tester.pumpAndSettle();
      expect(find.text('Migraine attack · 46 min'), findsNothing);
      expect(find.text('No plans recorded today'), findsWidgets,
          reason: 'plan subtitle returns unchanged after the end');
    });
  });
}

class _FakeHc extends HealthConnectService {
  @override
  Future<int?> readSleepMinutes(String dateStr) async => null;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];
}
