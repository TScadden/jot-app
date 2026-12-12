import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/friend_notification_surfacer.dart';
import 'package:tabs_lab/src/data/push_token_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// Tabs Wrapped — wrapped_ready push-tap path (NYE prep). Simulates
/// the FCM tap of the server's wrapped_ready message (jot-server
/// wrappedTick.js + pushService.js: data = {type: 'wrapped_ready',
/// notification_id, sender_id: '', year: '2026'}) through the real
/// PushNotificationHandler, wired the way main.dart wires it
/// (onWrappedTap → WrappedEntryScreen.routeForPushTap pushed on the
/// app navigator; onTapRoute → Community), and asserts the Wrapped
/// viewer is actually presented with its first card visible.
/// Deterministic: no network, no timers beyond pumps, no clock.

class _FakeNotifier implements FriendLocalNotifier {
  @override
  Future<bool> show({
    required int serverNotificationId,
    required String title,
    required String body,
  }) async =>
      true;
}

class _FakeWrappedService extends WrappedService {
  final WrappedPayload? canned;

  _FakeWrappedService(this.canned, WrappedViewedStore store)
      : super(viewedStore: store, backendFactory: () => TabsBackend());

  @override
  Future<WrappedPayload?> fetchAvailable() async => canned;
}

WrappedPayload _payload() => WrappedPayload(
      userId: 'u1',
      year: 2026,
      tier: 1,
      generatedAtMs: 1798761600000,
      partial: false,
      windowStart: '2026-01-01',
      windowEnd: '2026-12-31',
      cards: const [
        WrappedCard(
          cardId: 'framing',
          streamId: 'framing',
          fieldId: 'g1',
          kicker: 'TABS PRESENTS',
          heroValue: '2026',
          heroLabel: 'your year in review',
          body: 'It happened.',
          shareable: true,
        ),
      ],
    );

/// The server's wrapped_ready FCM message, data payload verbatim
/// from jot-server test/wrapped_push.test.js (C-S5/J-9).
const RemoteMessage _wrappedReady = RemoteMessage(
  messageId: 'msg-wrapped-501',
  data: {
    'type': 'wrapped_ready',
    'notification_id': '501',
    'sender_id': '',
    'year': '2026',
  },
  notification: RemoteNotification(
    title: 'Your 2026 Wrapped is ready',
    body: 'You showed up and wrote it down all year. '
        'Tap to see your year, card by card.',
  ),
);

void main() {
  late Map<String, String> disk;
  late Map<String, String> viewedMem;
  late WrappedViewedStore viewedStore;
  late WrappedPresentationService presentation;
  late GlobalKey<NavigatorState> navKey;
  late List<String> order;
  late List<int?> wrappedYears;

  setUp(() {
    disk = {};
    viewedMem = {};
    viewedStore = WrappedViewedStore(
      read: (k) async => viewedMem[k],
      write: (k, v) async => viewedMem[k] = v,
    );
    presentation = WrappedPresentationService.instance..debugReset();
    navKey = GlobalKey<NavigatorState>();
    order = [];
    wrappedYears = [];
  });

  tearDown(() => presentation.debugReset());

  PushNotificationHandler handlerFor(WrappedPayload? payload) {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    return PushNotificationHandler(
      surfacer: FriendNotificationSurfacer(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        notifier: _FakeNotifier(),
      ),
      markReadOne: (id) async {
        order.add('readOne:$id');
        return true;
      },
      onTapRoute: (id) {
        order.add('community:$id');
        navKey.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('COMMUNITY')),
        ));
      },
      onWrappedTap: (year) {
        order.add('wrapped');
        wrappedYears.add(year);
        final route = WrappedEntryScreen.routeForPushTap(
          presentation: presentation,
          wrappedService: _FakeWrappedService(payload, viewedStore),
          sessionStore: session,
          reducedMotion: true,
        );
        if (route != null) navKey.currentState!.push(route);
      },
    );
  }

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: const Scaffold(body: Text('home')),
    ));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets(
      'wrapped_ready tap presents the Wrapped viewer with its first card '
      'visible (never Community)', (tester) async {
    await pumpHome(tester);
    final handler = handlerFor(_payload());

    await tester.runAsync(() => handler.handleTap(_wrappedReady));
    await settle(tester);

    // The entry screen sits (offstage) under the opaque viewer.
    expect(find.byType(WrappedEntryScreen, skipOffstage: false),
        findsOneWidget);
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
    // The first card's kicker is on screen (hit-testable — not just
    // an offscreen share host).
    expect(
      find.byKey(const ValueKey('wrappedKicker_framing')).hitTestable(),
      findsOneWidget,
    );
    expect(find.text('COMMUNITY'), findsNothing);
    // D-6 bookkeeping still ran, then the Wrapped route — never
    // the Community route; the J-9 year rode through.
    expect(order, ['readOne:501', 'wrapped']);
    expect(wrappedYears, [2026]);
    // Opening the deck from the tap stamps it viewed, so the
    // app-root presenter will not present it a second time.
    expect(await viewedStore.isViewed('a@x.com', 2026), isTrue);
  });

  testWidgets(
      'wrapped_ready tap with no payload yet lands on the not-ready state',
      (tester) async {
    await pumpHome(tester);
    await tester.runAsync(() => handlerFor(null).handleTap(_wrappedReady));
    await settle(tester);

    expect(find.byType(WrappedViewerScreen), findsNothing);
    expect(find.byKey(const ValueKey('wrappedNotReady')), findsOneWidget);
    expect(find.text('COMMUNITY'), findsNothing);
  });

  testWidgets(
      'a wrapped_ready tap while the presenter holds the deck stacks no '
      'second viewer', (tester) async {
    await pumpHome(tester);
    presentation.hold(_payload(), 'a@x.com');
    await tester.runAsync(() => handlerFor(_payload()).handleTap(_wrappedReady));
    await settle(tester);

    expect(order, ['readOne:501', 'wrapped']);
    expect(find.byType(WrappedEntryScreen, skipOffstage: false),
        findsNothing);
    expect(find.text('COMMUNITY'), findsNothing);
  });

  testWidgets('a friend push tap still routes to Community', (tester) async {
    await pumpHome(tester);
    await tester.runAsync(() => handlerFor(_payload()).handleTap(
          const RemoteMessage(data: {
            'type': 'friend_streak_invite',
            'notification_id': '79',
            'sender_id': 'u-1',
          }),
        ));
    await settle(tester);

    expect(order, ['readOne:79', 'community:79']);
    expect(find.text('COMMUNITY'), findsOneWidget);
    expect(find.byType(WrappedEntryScreen), findsNothing);
  });

  test('wrappedYearOf parses the J-9 string year; absent is null', () {
    expect(PushNotificationHandler.wrappedYearOf(_wrappedReady), 2026);
    expect(
      PushNotificationHandler.wrappedYearOf(
          const RemoteMessage(data: {'type': 'wrapped_ready'})),
      isNull,
    );
  });
}
