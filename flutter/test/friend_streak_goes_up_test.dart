import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/data/friend_notification_surfacer.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/chest_drop_presenter.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_presenter.dart';
import 'package:tabs_lab/src/features/home/friend_streak_goes_up_screen.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_presenter.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';
import 'package:tabs_lab/src/features/home/streak_flame.dart';
import 'package:tabs_lab/src/features/home/streak_screen.dart';

/// Friend Streak goes-up package (Dec 3, 2026) — ACCEPTANCE
/// checks 2, 3, 4, 5, 10, 11, 12 (app side).
void main() {
  FriendStreakPairDto pair(
    String id,
    String name, {
    int count = 4,
    bool viewer = true,
    bool partnerDone = false,
    bool freezeKeptAlive = false,
    bool viewerNudgedToday = false,
  }) =>
      FriendStreakPairDto(
        pairId: id,
        partner: FriendStreakPartnerDto(
          userId: 'u-$id',
          nickname: name,
          tag: '10001',
        ),
        status: 'active',
        count: count,
        best: count,
        viewerFinishedToday: viewer,
        partnerFinishedToday: partnerDone,
        freezeKeptAlive: freezeKeptAlive,
        viewerNudgedToday: viewerNudgedToday,
      );

  Future<void> pumpScreen(
    WidgetTester tester,
    FriendStreaksDto dto, {
    NudgeSender? nudgeSender,
    Future<FriendStreaksDto?> Function()? refetch,
    GlobalKey<FriendStreakGoesUpScreenState>? screenKey,
    double width = 390,
  }) async {
    tester.view.physicalSize = Size(width * 2, 800 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FriendStreakGoesUpScreen(
          key: screenKey,
          dto: dto,
          dayKey: '2026-12-03',
          clientTabsDate: '2026-12-03',
          nudgeSender: nudgeSender,
          refetch: refetch,
        ),
      ),
    );
    await tester.pump();
  }

  group('goes-up screen flag table (D3)', () {
    testWidgets('all four viewer x partner combinations', (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [
          pair('p-tt', 'Both Done', count: 6, viewer: true, partnerDone: true),
          pair('p-tf', 'Viewer Only', count: 3, viewer: true),
          pair('p-ft', 'Partner Only', count: 7, viewer: false, partnerDone: true),
          pair('p-ff', 'Neither', count: 1, viewer: false),
        ]),
      );
      // (true,true): full row, DTO count, NEW both-finished line.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-tt')))
            .data,
        'You both finished your tasks today',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairCount-p-tt')))
            .data,
        '6',
      );
      expect(find.byKey(const Key('friendStreakNudge-p-tt')), findsNothing);
      // (true,false): gray row, standing count, J-1 line, Nudge ready.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-tf')))
            .data,
        'Their day is still open',
      );
      expect(find.byKey(const Key('friendStreakNudge-p-tf')), findsOneWidget);
      expect(find.text('Nudge'), findsWidgets);
      // (false,true) lag case: goes-up treatment at the DTO count.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-ft')))
            .data,
        'You both finished your tasks today',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairCount-p-ft')))
            .data,
        '7',
      );
      expect(find.byKey(const Key('friendStreakNudge-p-ft')), findsNothing);
      // (false,false): gray + nudge.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-ff')))
            .data,
        'Their day is still open',
      );
      expect(find.byKey(const Key('friendStreakNudge-p-ff')), findsOneWidget);
      // Marker anchor: the card carries the ValueKey.
      expect(find.byKey(const ValueKey('friendStreakGoesUp')), findsOneWidget);
      // No EDIT toggle on the goes-up heading (no-EDIT variant).
      expect(find.byKey(const Key('friendStreaksEditToggle')), findsNothing);
      expect(find.text('Friend Streaks'), findsOneWidget);
    });

    testWidgets('gray row treatment: gray flame + count, muted name',
        (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-gray', 'Gray Pal', count: 3)]),
      );
      final row = tester.widget<FriendStreakPairRow>(
        find.byType(FriendStreakPairRow),
      );
      expect(row.variant, FriendStreakRowVariant.gray);
      final icons = tester.widgetList<Icon>(find.descendant(
        of: find.byKey(const Key('friendStreakPairRow-p-gray')),
        matching: find.byIcon(Icons.local_fire_department),
      ));
      expect(icons.single.color, const Color(0xFF69727E));
      final count = tester.widget<Text>(
          find.byKey(const Key('friendStreakPairCount-p-gray')));
      expect(count.style!.color, const Color(0xFF69727E));
      expect(count.data, '3'); // standing count, never the would-be count
    });

    testWidgets('full-blue row renders the #6EC6FF flame (D4)',
        (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [
          pair('p-blue', 'Blue Pal',
              count: 5, partnerDone: true, freezeKeptAlive: true),
        ]),
      );
      final row = tester.widget<FriendStreakPairRow>(
        find.byType(FriendStreakPairRow),
      );
      expect(row.variant, FriendStreakRowVariant.fullBlue);
      final icon = tester.widget<Icon>(find.descendant(
        of: find.byKey(const Key('friendStreakPairRow-p-blue')),
        matching: find.byIcon(Icons.local_fire_department),
      ));
      expect(icon.color, const Color(0xFF6EC6FF));
    });

    testWidgets('360dp: gray row + Nudge pill stay on one line',
        (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-360', 'A Very Long Nickname Pal')]),
        width: 360,
      );
      expect(find.byKey(const Key('friendStreakNudge-p-360')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('nudge button state machine (D5/D7/D8)', () {
    test('nudgeOutcomeFor maps the binding literals', () {
      expect(nudgeOutcomeFor(200, {'success': true}), NudgeOutcome.sent);
      expect(
        nudgeOutcomeFor(409, {'code': 'NUDGE_CAP_REACHED'}),
        NudgeOutcome.sent,
      );
      expect(
        nudgeOutcomeFor(200, {'success': false, 'code': 'PREMISE_FAILED'}),
        NudgeOutcome.refetch,
      );
      expect(nudgeOutcomeFor(404, null), NudgeOutcome.refetch);
      expect(nudgeOutcomeFor(403, null), NudgeOutcome.refetch);
      expect(nudgeOutcomeFor(500, null), NudgeOutcome.failure);
      expect(nudgeOutcomeFor(null, null), NudgeOutcome.failure);
    });

    testWidgets('ready -> sending -> sent on success', (tester) async {
      final completer = Completer<NudgeOutcome>();
      var calls = 0;
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-1', 'Pal')]),
        nudgeSender: (_) {
          calls++;
          return completer.future;
        },
      );
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      expect(calls, 1);
      // Sending: the pill is disabled (a second tap sends nothing).
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      expect(calls, 1);
      completer.complete(NudgeOutcome.sent);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('friendStreakNudged-p-1')), findsOneWidget);
      expect(find.text('Nudged'), findsOneWidget);
      expect(find.byKey(const Key('friendStreakNudge-p-1')), findsNothing);
    });

    testWidgets('failure returns the button to ready', (tester) async {
      var calls = 0;
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-1', 'Pal')]),
        nudgeSender: (_) async {
          calls++;
          return NudgeOutcome.failure;
        },
      );
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      await tester.pump();
      expect(calls, 1);
      expect(find.byKey(const Key('friendStreakNudge-p-1')), findsOneWidget);
      expect(find.byKey(const Key('friendStreakNudged-p-1')), findsNothing);
    });

    testWidgets('PREMISE_FAILED re-fetches and flips the row',
        (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-1', 'Pal', count: 3)]),
        nudgeSender: (_) async => NudgeOutcome.refetch,
        refetch: () async => FriendStreaksDto(pairs: [
          pair('p-1', 'Pal', count: 4, partnerDone: true),
        ]),
      );
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-1')))
            .data,
        'You both finished your tasks today',
      );
      expect(find.byKey(const Key('friendStreakNudge-p-1')), findsNothing);
    });

    testWidgets('viewerNudgedToday renders SENT without a tap (D7)',
        (tester) async {
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [
          pair('p-1', 'Pal', viewerNudgedToday: true),
        ]),
      );
      expect(find.byKey(const Key('friendStreakNudged-p-1')), findsOneWidget);
      expect(find.text('Nudged'), findsOneWidget);
    });

    testWidgets('resume re-fetch flips gray to goes-up; SENDING survives',
        (tester) async {
      final screenKey = GlobalKey<FriendStreakGoesUpScreenState>();
      final completer = Completer<NudgeOutcome>();
      var calls = 0;
      var flipped = false;
      await pumpScreen(
        tester,
        FriendStreaksDto(pairs: [pair('p-1', 'Pal', count: 3)]),
        screenKey: screenKey,
        nudgeSender: (_) {
          calls++;
          return completer.future;
        },
        refetch: () async => flipped
            ? FriendStreaksDto(pairs: [
                pair('p-1', 'Pal', count: 4, partnerDone: true),
              ])
            : FriendStreaksDto(pairs: [pair('p-1', 'Pal', count: 3)]),
      );
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      expect(calls, 1);
      // Re-fetch while SENDING (stale data): state must not regress.
      await screenKey.currentState!.refetchNow();
      await tester.pump();
      await tester.tap(find.byKey(const Key('friendStreakNudge-p-1')));
      await tester.pump();
      expect(calls, 1); // still sending - no second POST
      completer.complete(NudgeOutcome.sent);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('friendStreakNudged-p-1')), findsOneWidget);
      // Partner finishes; the next re-fetch flips the row.
      flipped = true;
      await screenKey.currentState!.refetchNow();
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('friendStreakPairStatus-p-1')))
            .data,
        'You both finished your tasks today',
      );
    });
  });

  group('hold service (D1)', () {
    setUp(() => FriendStreakGoesUpService.instance.debugReset());
    tearDown(() => FriendStreakGoesUpService.instance.debugReset());

    PendingFriendStreakGoesUp pending(String day) => PendingFriendStreakGoesUp(
          dto: FriendStreaksDto(pairs: [pair('p-1', 'Pal')]),
          dayKey: day,
          clientTabsDate: day,
        );

    test('marker is the dual-anchor literal', () {
      expect(FriendStreakGoesUpService.marker, 'friendStreakGoesUp');
    });

    test('exactly-once per dayKey: second hold and re-begin are no-ops',
        () async {
      final svc = FriendStreakGoesUpService.instance;
      svc.beginDeciding('2026-12-03');
      svc.hold(pending('2026-12-03'));
      svc.hold(pending('2026-12-03'));
      expect(svc.pending, isNotNull);
      var shows = 0;
      await svc.presentHeld(svc.pending!, () async => shows++);
      expect(shows, 1);
      // Dismissal settles the day: a re-hold never re-presents.
      svc.beginDeciding('2026-12-03');
      expect(svc.isDeciding, isFalse);
      svc.hold(pending('2026-12-03'));
      expect(svc.pending, isNull);
    });

    test('skip is terminal for the dayKey', () {
      final svc = FriendStreakGoesUpService.instance;
      svc.beginDeciding('2026-12-03');
      svc.skip('2026-12-03');
      expect(svc.isDeciding, isFalse);
      svc.hold(pending('2026-12-03'));
      expect(svc.pending, isNull);
    });

    test('DECIDING deadline: an expired decision drops the hold', () {
      final svc = FriendStreakGoesUpService.instance;
      var now = DateTime(2026, 12, 3, 12);
      svc.nowFn = () => now;
      svc.beginDeciding('2026-12-03');
      expect(svc.decidingExpired, isFalse);
      now = now.add(const Duration(seconds: 6));
      expect(svc.decidingExpired, isTrue);
      svc.hold(pending('2026-12-03'));
      expect(svc.pending, isNull);
      expect(svc.isDeciding, isFalse);
    });
  });

  group('presenter stage order', () {
    setUp(() {
      FriendStreakGoesUpService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      ChestDropService.instance.debugReset();
    });
    tearDown(() {
      FriendStreakGoesUpService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      ChestDropService.instance.debugReset();
    });

    testWidgets(
        'dismissal-during-push race: DECIDING entered at hold time still '
        'presents after the celebration clears', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final goesUp = FriendStreakGoesUpService.instance;
      final celebration = StreakCelebrationService.instance;
      // No celebration PRESENTER in this tree: the celebration
      // service holds the pending celebration (its stage-owned
      // state) without pushing its route, and the test consumes
      // it manually below - the goes-up presenter must wait on
      // the pending state, then present once it clears.
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => FriendStreakGoesUpPresenter(
            navigatorKey: navKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      // The completion holds the celebration AND enters DECIDING
      // (the push is still in flight at this point in production).
      const day = '2026-12-03';
      final celeb = PendingStreakCelebration(
        data: const StreakCelebrationData(
          count: 6,
          week: [],
          isMilestoneDay: false,
        ),
        dayKey: day,
      );
      celebration.hold(celeb);
      goesUp.beginDeciding(day);
      await tester.pump();
      // The fetch lands after the celebration was consumed: the
      // goes-up hold must still present (never eaten by the race).
      await celebration.presentHeld(celeb, () async {});
      goesUp.hold(PendingFriendStreakGoesUp(
        dto: FriendStreaksDto(pairs: [pair('p-1', 'Pal')]),
        dayKey: day,
        clientTabsDate: day,
      ));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(FriendStreakGoesUpScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('friendStreakGoesUp')), findsOneWidget);
    });

    testWidgets('backgrounded hold presents on next foreground registration',
        (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final goesUp = FriendStreakGoesUpService.instance;
      goesUp.hold(PendingFriendStreakGoesUp(
        dto: FriendStreaksDto(pairs: [pair('p-1', 'Pal')]),
        dayKey: '2026-12-03',
        clientTabsDate: '2026-12-03',
      ));
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => FriendStreakGoesUpPresenter(
            navigatorKey: navKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(FriendStreakGoesUpScreen), findsOneWidget);
    });
  });

  group('chest guard (D2)', () {
    setUp(() {
      FriendStreakGoesUpService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      ChestDropService.instance.debugReset();
    });
    tearDown(() {
      FriendStreakGoesUpService.instance.debugReset();
      StreakCelebrationService.instance.debugReset();
      ChestDropService.instance.debugReset();
    });

    FakeChestService fakeChests() => FakeChestService();

    testWidgets('chest waits while goes-up DECIDING, proceeds after skip',
        (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final chests = fakeChests();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => ChestDropPresenter(
            navigatorKey: navKey,
            chestService: chests.service,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      FriendStreakGoesUpService.instance.beginDeciding('2026-12-03');
      ChestDropService.instance
          .hold(const ChestDrop(id: 'c1', tier: ChestTier.streak));
      await tester.pump(const Duration(milliseconds: 1200));
      expect(find.byKey(const Key('chestTierLabel')), findsNothing);
      FriendStreakGoesUpService.instance.skip('2026-12-03');
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();
      expect(find.byKey(const Key('chestTierLabel')), findsOneWidget);
    });

    testWidgets('DECIDING deadline expiry lets the chest proceed',
        (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final chests = fakeChests();
      final svc = FriendStreakGoesUpService.instance;
      var now = DateTime(2026, 12, 3, 12);
      svc.nowFn = () => now;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          builder: (context, child) => ChestDropPresenter(
            navigatorKey: navKey,
            chestService: chests.service,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      svc.beginDeciding('2026-12-03');
      ChestDropService.instance
          .hold(const ChestDrop(id: 'c2', tier: ChestTier.streak));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('chestTierLabel')), findsNothing);
      now = now.add(const Duration(seconds: 6));
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();
      expect(find.byKey(const Key('chestTierLabel')), findsOneWidget);
    });
  });

  group('blue-fire swap (D10)', () {
    testWidgets('StreakFreezeDayCircle renders fill + navy flame glyph',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: StreakFreezeDayCircle(size: 32)),
        ),
      );
      final container = tester.widget<Container>(find
          .descendant(
            of: find.byType(StreakFreezeDayCircle),
            matching: find.byType(Container),
          )
          .first);
      expect(
        (container.decoration as BoxDecoration).color,
        const Color(0xFF6EC6FF),
      );
      final icon = tester.widget<Icon>(find.descendant(
        of: find.byType(StreakFreezeDayCircle),
        matching: find.byType(Icon),
      ));
      expect(icon.icon, Icons.local_fire_department);
      expect(icon.color, const Color(0xFF0D1428));
    });
  });

  group('surfacer nudge type (D9 + Juno J-4/J-5)', () {
    ({FriendNotificationSurfacer surfacer, FakeNotifier notifier}) harness(
      Map<String, String> disk,
    ) {
      final notifier = FakeNotifier();
      final surfacer = FriendNotificationSurfacer(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        notifier: notifier,
      );
      return (surfacer: surfacer, notifier: notifier);
    }

    FriendNotificationDto row(
      int id, {
      String message = 'Mom nudged you to finish your tasks today.',
      String? sender = 'Mom',
    }) =>
        FriendNotificationDto(
          id: id,
          type: 'friend_streak_nudge',
          message: message,
          isRead: false,
          createdAt: '2026-12-03T19:00:00Z',
          senderNickname: sender,
        );

    test('nudge type is friend-class with the J-5 title', () {
      expect(
        FriendNotificationSurfacer.friendClassTypes
            .contains('friend_streak_nudge'),
        isTrue,
      );
      expect(
        FriendNotificationSurfacer.titleForType('friend_streak_nudge'),
        'New friend streak nudge',
      );
      expect(
        FriendNotificationSurfacer.bodyTemplateFor(
            'friend_streak_nudge', 'Mom'),
        'Mom nudged you to finish your tasks today.',
      );
    });

    test('new nudge row posts exactly once, deduped across restart',
        () async {
      final disk = <String, String>{};
      final h = harness(disk);
      expect(await h.surfacer.surfaceNew([row(70)]), 1);
      expect(h.notifier.calls.single.title, 'New friend streak nudge');
      expect(
        h.notifier.calls.single.body,
        'Mom nudged you to finish your tasks today.',
      );
      expect(await h.surfacer.surfaceNew([row(70)]), 0);
      final h2 = harness(disk);
      expect(await h2.surfacer.surfaceNew([row(70)]), 0);
      expect(h2.notifier.calls, isEmpty);
    });

    test('empty message + empty sender name renders with your-friend '
        'fallback instead of skipping (Juno binding note)', () async {
      final disk = <String, String>{};
      final h = harness(disk);
      expect(
        await h.surfacer.surfaceNew([row(71, message: '', sender: '')]),
        1,
      );
      expect(
        h.notifier.calls.single.body,
        'your friend nudged you to finish your tasks today.',
      );
      // Null sender (the surfacePush shape) behaves the same.
      final h2 = harness(<String, String>{});
      expect(
        await h2.surfacer.surfacePush(id: 72, type: 'friend_streak_nudge', body: ''),
        1,
      );
      expect(
        h2.notifier.calls.single.body,
        'your friend nudged you to finish your tasks today.',
      );
    });

    test('generic empty-name skip still applies to other types', () async {
      final disk = <String, String>{};
      final notifier = FakeNotifier();
      final surfacer = FriendNotificationSurfacer(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        notifier: notifier,
      );
      expect(
        await surfacer.surfaceNew([
          FriendNotificationDto(
            id: 73,
            type: 'friend_streak_invite',
            message: '',
            isRead: false,
            createdAt: '2026-12-03T19:00:00Z',
            senderNickname: '',
          ),
        ]),
        0,
      );
      expect(notifier.calls, isEmpty);
    });

    test('foreground push with a body surfaces via surfacePush', () async {
      final h = harness(<String, String>{});
      expect(
        await h.surfacer.surfacePush(
          id: 74,
          type: 'friend_streak_nudge',
          body: 'Mom nudged you to finish your tasks today.',
        ),
        1,
      );
      expect(h.notifier.calls.single.title, 'New friend streak nudge');
    });
  });
}

class FakeNotifier implements FriendLocalNotifier {
  final List<({int id, String title, String body})> calls = [];

  @override
  Future<bool> show({
    required int serverNotificationId,
    required String title,
    required String body,
  }) async {
    calls.add((id: serverNotificationId, title: title, body: body));
    return true;
  }
}

class FakeChestService {
  final Map<String, String> disk = {};
  late final ChestService service = ChestService(
    fetchInventory: () async => null,
    openCall: (id) async => ChestOpenResult(
      tapOutcomes: const [false, false, false],
      finalTier: ChestTier.streak,
      gemsGranted: ChestTier.streak.payout,
      newBalance: 500,
    ),
    readValue: (key) async => disk[key],
    writeValue: (key, value) async => disk[key] = value,
  );
}
