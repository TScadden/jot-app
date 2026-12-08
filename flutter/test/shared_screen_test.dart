import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/connections/connect_ai_screen.dart';
import 'package:tabs_lab/src/features/connections/shared_screen.dart';

import 'test_helpers.dart';

/// Shared Home (Dec 6, 2026) — the Shared screen + its Connected
/// Apps entry.
///
/// The fake below keeps ONE in-memory share store behind the
/// same TabsBackend methods BOTH sharing surfaces call, so the
/// wiring read-back test (S9) can prove the surfaces share state:
/// a toggle written on the Shared screen must read back on the
/// Connect an AI screen after a fresh load, and vice versa —
/// there is no second store to drift.
///
/// Copy assertions use the Juno strings as independent literals
/// (JUNO-RULING.md in the package; ShareCopy / SharedCopy in
/// connect_ai_screen.dart).
class FakeSharedBackend extends TabsBackend {
  FakeSharedBackend()
      : super(
          client: MockClient((req) async => http.Response('{}', 404)),
          sessionStore: FakeSessionStore(),
        );

  List<FriendDto> friends = const [];
  List<DataShareDto> outgoing = [];
  List<DataShareDto> incoming = [];
  List<ShareLastReadDto> lastReads = const [];
  bool delegatesOn = false;
  List<Map<String, dynamic>> grants = [];

  final List<List<String>> categoryWrites = [];
  final List<String> acceptedIds = [];
  final List<String> declinedIds = [];
  final List<String> revokedIds = [];
  final List<String> removedIncomingIds = [];
  bool removeIncomingOk = true;
  final List<String> createdFor = [];

  @override
  Future<List<FriendDto>> fetchFriendsList() async => friends;

  @override
  Future<List<DataShareDto>?> fetchOutgoingShares() async =>
      List.of(outgoing);

  @override
  Future<List<DataShareDto>?> fetchIncomingShares() async =>
      List.of(incoming);

  @override
  Future<List<ShareLastReadDto>?> fetchShareLastReads() async =>
      lastReads;

  @override
  Future<({bool isUnlimited, bool isAdmin})?> fetchMembershipOrNull()
      async =>
      (isUnlimited: true, isAdmin: false);

  @override
  Future<List<AiConnectionDto>?> fetchAiConnections() async => const [];

  @override
  Future<DataShareDto?> createDataShare(
      String recipientId, List<String> categories) async {
    createdFor.add(recipientId);
    String? nickname;
    for (final f in friends) {
      if (f.id == recipientId) nickname = f.nickname;
    }
    final dto = DataShareDto(
      id: 'share-new',
      otherId: recipientId,
      otherNickname: nickname ?? '',
      otherTag: '00001',
      categories: List.of(categories),
      status: 'pending',
    );
    outgoing = [...outgoing, dto];
    return dto;
  }

  @override
  Future<bool> acceptDataShare(String shareId) async {
    acceptedIds.add(shareId);
    incoming = [
      for (final s in incoming)
        if (s.id == shareId) s.copyWith(status: 'accepted') else s,
    ];
    return true;
  }

  @override
  Future<bool> declineDataShare(String shareId) async {
    declinedIds.add(shareId);
    return true;
  }

  @override
  Future<bool> revokeDataShare(String shareId) async {
    revokedIds.add(shareId);
    outgoing = [for (final s in outgoing) if (s.id != shareId) s];
    return true;
  }

  @override
  Future<bool> removeIncomingDataShare(String shareId) async {
    removedIncomingIds.add(shareId);
    if (!removeIncomingOk) return false;
    incoming = [
      for (final s in incoming)
        if (s.id == shareId) s.copyWith(status: 'revoked') else s,
    ];
    return true;
  }

  @override
  Future<bool> updateDataShareCategories(
      String shareId, List<String> categories) async {
    categoryWrites.add(List.of(categories));
    outgoing = [
      for (final s in outgoing)
        if (s.id == shareId)
          s.copyWith(categories: List.of(categories))
        else
          s,
    ];
    return true;
  }

  @override
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    if (path == '/api/labs/ai-features') {
      return (
        status: 200,
        body: <String, dynamic>{
          'coach_context': true,
          'about_test': false,
          'mcp_delegates': delegatesOn,
        }
      );
    }
    if (path == '/api/labs/mcp-grants' && method == 'GET') {
      return (
        status: 200,
        body: <String, dynamic>{'grants': grants}
      );
    }
    return (status: 404, body: null);
  }
}

DataShareDto share({
  required String id,
  required String otherId,
  String nickname = 'Jeff',
  String status = 'accepted',
  List<String> categories = const [],
}) =>
    DataShareDto(
      id: id,
      otherId: otherId,
      otherNickname: nickname,
      otherTag: '00001',
      categories: categories,
      status: status,
      createdAt: DateTime(2026, 11, 24, 12),
    );

Future<void> pumpShared(WidgetTester tester, FakeSharedBackend backend) {
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(MaterialApp(
    home: SharedScreen(backend: backend),
  ));
}

bool switchValue(WidgetTester tester, Finder tile) {
  final sw = find.descendant(of: tile, matching: find.byType(Switch));
  return tester.widget<Switch>(sw).value;
}

bool groupSwitchValue(WidgetTester tester, String key) =>
    tester.widget<Switch>(find.byKey(ValueKey(key))).value;

void main() {
  group('Shared screen — outgoing, grouped taxonomy (S6)', () {
    testWidgets(
        'heart group bulk toggle writes all four member keys; '
        'member toggle writes one', (tester) async {
      final backend = FakeSharedBackend()
        ..outgoing = [
          share(id: 's1', otherId: 'u-jeff', categories: ['sleep']),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();

      expect(find.text("You're sharing with"), findsOneWidget);
      expect(find.text('Jeff'), findsOneWidget);

      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();

      // The group renders with Juno's ruled name; the mixed /
      // empty group reads OFF on its bulk switch.
      const groupKey = 'group_toggle_s1_Heart and blood pressure';
      expect(find.text('Heart and blood pressure'), findsOneWidget);
      expect(groupSwitchValue(tester, groupKey), isFalse);

      // One tap on the group switch turns the whole group on:
      // the PUT carries the four heart members + the existing
      // sleep key, nothing else.
      await tester.tap(find.byKey(const ValueKey(groupKey)));
      await tester.pumpAndSettle();
      expect(backend.categoryWrites, hasLength(1));
      expect(
        backend.categoryWrites.single.toSet(),
        {
          'sleep',
          'heart_rate_spikes',
          'resting_heart_rate',
          'hrv',
          'blood_pressure',
        },
      );

      // Expand the group: members show Juno's names; flipping
      // one member writes exactly that one key's delta.
      await tester.tap(find.byKey(
          const ValueKey('group_expand_s1_Heart and blood pressure')));
      await tester.pumpAndSettle();
      expect(find.text('Resting heart rate'), findsOneWidget);
      expect(find.text('HRV'), findsOneWidget);
      final hrvTile =
          find.byKey(const ValueKey('manage_cat_s1_hrv'));
      expect(switchValue(tester, hrvTile), isTrue);
      await tester.tap(hrvTile);
      await tester.pumpAndSettle();
      expect(backend.categoryWrites, hasLength(2));
      expect(
        backend.categoryWrites.last.toSet(),
        {'sleep', 'heart_rate_spikes', 'resting_heart_rate', 'blood_pressure'},
      );
    });

    testWidgets('single-key groups render and write (Water)',
        (tester) async {
      final backend = FakeSharedBackend()
        ..outgoing = [share(id: 's1', otherId: 'u-jeff')];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      const waterKey = 'group_toggle_s1_Water';
      expect(find.byKey(const ValueKey(waterKey)), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey(waterKey)));
      await tester.pumpAndSettle();
      expect(backend.categoryWrites.single, ['water']);
    });

    testWidgets('stop sharing confirms with the signed copy and '
        'revokes through the same path', (tester) async {
      final backend = FakeSharedBackend()
        ..outgoing = [share(id: 's1', otherId: 'u-jeff')];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop sharing'));
      await tester.pumpAndSettle();
      expect(find.text('Stop sharing with Jeff?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm_stop_sharing')));
      await tester.pumpAndSettle();
      expect(backend.revokedIds, ['s1']);
      // The person is gone and the empty state takes over.
      expect(
        find.text("You're not sharing with anyone, and no one is "
            'sharing with you right now.'),
        findsOneWidget,
      );
    });

    testWidgets('pending outgoing renders with Cancel request',
        (tester) async {
      final backend = FakeSharedBackend()
        ..outgoing = [
          share(
              id: 's9',
              otherId: 'u-jeff',
              status: 'pending',
              categories: ['sleep']),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(find.text('Waiting for Jeff to accept'), findsOneWidget);
      await tester.tap(find.text('Cancel request'));
      await tester.pumpAndSettle();
      expect(backend.revokedIds, ['s9']);
    });
  });

  group('Shared screen — incoming (S7)', () {
    testWidgets('offer accept calls accept and renders the '
        'active row with the v2 category names', (tester) async {
      final backend = FakeSharedBackend()
        ..incoming = [
          share(
            id: 'in1',
            otherId: 'u-mom',
            nickname: 'Mom',
            status: 'pending',
            categories: ['water', 'habits'],
          ),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(find.text('Shared with you'), findsOneWidget);
      expect(
        find.textContaining('Mom is offering to share: Water, Habits.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('accept_share_in1')));
      await tester.pumpAndSettle();
      expect(backend.acceptedIds, ['in1']);
      expect(
        find.textContaining('Sharing Water, Habits with you since'),
        findsOneWidget,
      );
    });

    testWidgets('offer decline calls decline and shows the '
        'signed declined line', (tester) async {
      final backend = FakeSharedBackend()
        ..incoming = [
          share(
            id: 'in1',
            otherId: 'u-mom',
            nickname: 'Mom',
            status: 'pending',
            categories: ['sleep'],
          ),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('decline_share_in1')));
      await tester.pumpAndSettle();
      expect(backend.declinedIds, ['in1']);
      expect(
        find.text("You said no to Mom's share, so your AI can't read "
            'any of their data.'),
        findsOneWidget,
      );
    });
  });

  // sharing-audit-fixes (a): recipient-side Remove on an accepted
  // incoming share. Copy literals are the strings ruled as written
  // by crew Juno (VERA-REVIEW section 2), asserted as independent
  // literals.
  group('Recipient-side Remove (sharing-audit-fixes a)', () {
    DataShareDto acceptedFromMom() => share(
          id: 'in1',
          otherId: 'u-mom',
          nickname: 'Mom',
          status: 'accepted',
          categories: ['sleep'],
        );
    const activeLine = 'Sharing Sleep with you since';

    Future<void> openConfirm(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('remove_incoming_in1')));
      await tester.pumpAndSettle();
      expect(find.text("Remove Mom's share?"), findsOneWidget);
      expect(
        find.text("Your AI will stop being able to read Mom's data right "
            'away. Anything it already read stays with that company, '
            "under its own privacy policy — removing can't take that "
            'back. Mom can send you a new request later.'),
        findsOneWidget,
      );
    }

    testWidgets('confirm removes through the RECIPIENT endpoint and '
        'the active row leaves', (tester) async {
      final backend = FakeSharedBackend()..incoming = [acceptedFromMom()];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(find.textContaining(activeLine), findsOneWidget);
      await openConfirm(tester);
      await tester
          .tap(find.byKey(const ValueKey('confirm_remove_incoming')));
      await tester.pumpAndSettle();
      expect(backend.removedIncomingIds, ['in1']);
      // Never the sharer's revoke path.
      expect(backend.revokedIds, isEmpty);
      expect(find.textContaining(activeLine), findsNothing);
    });

    testWidgets('cancel leaves the share untouched', (tester) async {
      final backend = FakeSharedBackend()..incoming = [acceptedFromMom()];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await openConfirm(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(backend.removedIncomingIds, isEmpty);
      expect(find.textContaining(activeLine), findsOneWidget);
    });

    testWidgets('a failed remove shows the action error and keeps the '
        'row', (tester) async {
      final backend = FakeSharedBackend()
        ..incoming = [acceptedFromMom()]
        ..removeIncomingOk = false;
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await openConfirm(tester);
      await tester
          .tap(find.byKey(const ValueKey('confirm_remove_incoming')));
      await tester.pumpAndSettle();
      expect(backend.removedIncomingIds, ['in1']);
      expect(find.text("Couldn't do that right now — try again."),
          findsOneWidget);
      expect(find.textContaining(activeLine), findsOneWidget);
    });

    testWidgets('a pending offer carries no Remove (Decline covers it)',
        (tester) async {
      final backend = FakeSharedBackend()
        ..incoming = [
          share(
            id: 'in1',
            otherId: 'u-mom',
            nickname: 'Mom',
            status: 'pending',
            categories: ['sleep'],
          ),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('remove_incoming_in1')), findsNothing);
    });

    testWidgets('Connect an AI parity: the same Remove ends the share',
        (tester) async {
      final backend = FakeSharedBackend()..incoming = [acceptedFromMom()];
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: ConnectAiScreen(backend: backend),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining(activeLine), findsOneWidget);
      await openConfirm(tester);
      await tester
          .tap(find.byKey(const ValueKey('confirm_remove_incoming')));
      await tester.pumpAndSettle();
      expect(backend.removedIncomingIds, ['in1']);
      expect(backend.revokedIds, isEmpty);
      expect(find.textContaining(activeLine), findsNothing);
    });
  });

  group('Shared screen — empty state + create (S5/S6)', () {
    testWidgets('empty state renders Juno\'s both-directions '
        'line; no-friends picker line below', (tester) async {
      final backend = FakeSharedBackend();
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(
        find.text("You're not sharing with anyone, and no one is "
            'sharing with you right now.'),
        findsOneWidget,
      );
      expect(
        find.text('No friends to share with yet. Add a friend in '
            'Community first, then come back here.'),
        findsOneWidget,
      );
      expect(find.text('People who can pull your lab results'),
          findsNothing);
    });

    testWidgets('create flow: friend pick, flat v2 toggles, '
        'honesty block, send creates the pending share',
        (tester) async {
      final backend = FakeSharedBackend()
        ..friends = const [
          FriendDto(
              id: 'u-jeff',
              nickname: 'Jeff',
              tag: '00001',
              status: 'accepted',
              level: 1),
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      // The picker is inline on the screen: tap the friend card
      // and the category step opens under it.
      await tester.tap(find.text('Jeff'));
      await tester.pumpAndSettle();
      // The full flat taxonomy is on the create step, incl. the
      // new v2 names.
      expect(find.text('Blood pressure'), findsOneWidget);
      expect(find.text('Habits'), findsOneWidget);
      expect(
        find.textContaining("Heads up: what you share doesn't go "
            'straight to your friend.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('pick_cat_water')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send_share_request')));
      await tester.pumpAndSettle();
      expect(backend.createdFor, ['u-jeff']);
      expect(find.text('Waiting for Jeff to accept'), findsOneWidget);
    });
  });

  group('Shared screen — labs delegates flag (S8)', () {
    testWidgets('flag ON: the people section renders from the '
        'same grants endpoint', (tester) async {
      final backend = FakeSharedBackend()
        ..delegatesOn = true
        ..grants = [
          {
            'delegate_user_id': 'u-dad',
            'delegate_name': 'Dad',
            'delegate_tag': '71298',
            'status': 'active',
            'version': 1,
          },
        ];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      expect(find.text('People who can pull your lab results'),
          findsOneWidget);
      expect(find.text('Dad can pull your lab results.'),
          findsOneWidget);
      expect(
        find.text('Lab sharing is on for the people listed below.'),
        findsOneWidget,
      );
    });
  });

  group('Wiring read-back (S9)', () {
    testWidgets('a toggle on the Shared screen reads back on '
        'Connect an AI after a fresh load, and vice versa',
        (tester) async {
      final backend = FakeSharedBackend()
        ..outgoing = [share(id: 's1', otherId: 'u-jeff')];
      await pumpShared(tester, backend);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('group_toggle_s1_Water')));
      await tester.pumpAndSettle();
      expect(backend.outgoing.single.categories, ['water']);

      // Fresh Connect an AI load over the SAME backend store:
      // its manage view must show Water already on.
      await tester.pumpWidget(MaterialApp(
        home: ConnectAiScreen(backend: backend),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      final waterTile = find.widgetWithText(SwitchListTile, 'Water');
      expect(waterTile, findsOneWidget);
      expect(switchValue(tester, waterTile), isTrue);

      // And back the other way: turn Sleep on here, reload the
      // Shared screen, the Sleep group switch reads ON.
      await tester.tap(find.widgetWithText(SwitchListTile, 'Sleep'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(
        home: SharedScreen(backend: backend),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      expect(groupSwitchValue(tester, 'group_toggle_s1_Sleep'), isTrue);
      expect(groupSwitchValue(tester, 'group_toggle_s1_Water'), isTrue);
    });
  });
}
