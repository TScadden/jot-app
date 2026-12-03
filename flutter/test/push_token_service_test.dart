import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/friend_notification_surfacer.dart';
import 'package:tabs_lab/src/data/push_token_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Push infrastructure (Dec 3, 2026) — PushTokenService lifecycle
/// + PushNotificationHandler evidence (A-3 / A-5 shapes, unit
/// level):
/// - register on login/restore posts the current token;
/// - a token-refresh event re-posts the rotated token;
/// - logout unregisters server-side BEFORE deleteToken();
/// - every failure is silent (never throws into login/Home);
/// - a foreground push posts exactly once through the surfacer's
///   shared path, and the shared dedupe set then suppresses the
///   poll copy of the same row (A-3);
/// - a push tap writes the dedupe set, calls read-one, and only
///   then routes (D-6 order).

class _FakeTokenSource implements PushTokenSource {
  final List<String> events;
  String? token = 'tok-1';
  bool throwOnGet = false;
  final StreamController<String> refreshController =
      StreamController<String>.broadcast();

  _FakeTokenSource(this.events);

  @override
  Future<String?> getToken() async {
    events.add('getToken');
    if (throwOnGet) throw StateError('firebase not initialised');
    return token;
  }

  @override
  Stream<String> get onTokenRefresh => refreshController.stream;

  @override
  Future<void> deleteToken() async {
    events.add('deleteToken');
  }
}

class _FakeNotifier implements FriendLocalNotifier {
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

RemoteMessage _pushMessage({
  required String type,
  required String notificationId,
  String body = 'Boston Scadden invited you to a friend streak.',
}) {
  return RemoteMessage(
    messageId: 'msg-$notificationId',
    data: {'type': type, 'notification_id': notificationId, 'sender_id': 'u-1'},
    notification: RemoteNotification(title: 'wire title (unused)', body: body),
  );
}

FriendNotificationDto _row(int id, String type) => FriendNotificationDto(
      id: id,
      type: type,
      message: 'Boston Scadden invited you to a friend streak.',
      isRead: false,
      createdAt: '2026-12-03T19:00:00Z',
      senderNickname: 'Boston Scadden',
    );

void main() {
  group('PushTokenService lifecycle', () {
    late List<String> events;
    late _FakeTokenSource source;
    late List<String> registered;
    late List<String> unregistered;
    late PushTokenService service;

    setUp(() {
      events = <String>[];
      source = _FakeTokenSource(events);
      registered = <String>[];
      unregistered = <String>[];
      service = PushTokenService(
        source: source,
        registerToken: (token) async {
          registered.add(token);
          events.add('register:$token');
          return true;
        },
        unregisterToken: (token) async {
          unregistered.add(token);
          events.add('unregister:$token');
          return true;
        },
      );
    });

    tearDown(() => service.dispose());

    test('register (login/restore) posts the current token', () async {
      await service.registerCurrentToken();
      expect(registered, ['tok-1']);
    });

    test('token refresh re-posts the rotated token', () async {
      await service.registerCurrentToken();
      source.refreshController.add('tok-2');
      await Future<void>.delayed(Duration.zero);
      expect(registered, ['tok-1', 'tok-2']);
    });

    test('logout unregisters BEFORE deleteToken', () async {
      await service.registerCurrentToken();
      events.clear();
      await service.unregisterCurrentToken();
      expect(unregistered, ['tok-1']);
      expect(events, ['unregister:tok-1', 'deleteToken']);
    });

    test('logout with no prior register still deletes the token',
        () async {
      await service.unregisterCurrentToken();
      expect(unregistered, ['tok-1']); // read from the source
      expect(events.last, 'deleteToken');
    });

    test('failure-silent: getToken throwing never escapes', () async {
      source.throwOnGet = true;
      await service.registerCurrentToken(); // must not throw
      expect(registered, isEmpty);
      await service.unregisterCurrentToken(); // must not throw
      expect(events, contains('deleteToken'));
    });

    test('failure-silent: a throwing register callback never escapes',
        () async {
      final failing = PushTokenService(
        source: source,
        registerToken: (token) async => throw StateError('offline'),
        unregisterToken: (token) async => throw StateError('offline'),
      );
      addTearDown(failing.dispose);
      await failing.registerCurrentToken(); // must not throw
      await failing.unregisterCurrentToken(); // must not throw
      expect(events, contains('deleteToken'));
    });

    test('null token registers nothing', () async {
      source.token = null;
      await service.registerCurrentToken();
      expect(registered, isEmpty);
    });
  });

  group('PushNotificationHandler', () {
    late Map<String, String> disk;
    late _FakeNotifier notifier;
    late FriendNotificationSurfacer surfacer;
    late List<String> order;
    late PushNotificationHandler handler;

    setUp(() {
      disk = <String, String>{};
      notifier = _FakeNotifier();
      surfacer = FriendNotificationSurfacer(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        notifier: notifier,
      );
      order = <String>[];
      handler = PushNotificationHandler(
        surfacer: surfacer,
        markReadOne: (id) async {
          order.add('readOne:$id');
          return true;
        },
        onTapRoute: (id) => order.add('route:$id'),
      );
    });

    test(
        'foreground push posts exactly once via the shared path; '
        'the dedupe set then suppresses the poll copy', () async {
      await handler.handleForegroundMessage(
        _pushMessage(type: 'friend_streak_invite', notificationId: '77'),
      );
      expect(notifier.calls, hasLength(1));
      expect(notifier.calls.single.id, 77);
      // The Juno title comes from the surfacer's table, NOT the wire.
      expect(notifier.calls.single.title, 'New friend streak invite');
      expect(notifier.calls.single.body,
          'Boston Scadden invited you to a friend streak.');

      // A second identical arrival posts nothing (shared dedupe).
      await handler.handleForegroundMessage(
        _pushMessage(type: 'friend_streak_invite', notificationId: '77'),
      );
      expect(notifier.calls, hasLength(1));

      // The subsequent Community poll posts nothing for that id.
      expect(await surfacer.surfaceNew([_row(77, 'friend_streak_invite')]), 0);
      expect(notifier.calls, hasLength(1));
    });

    test('foreground push with an unknown type or no id posts nothing',
        () async {
      await handler.handleForegroundMessage(
        _pushMessage(type: 'data_share', notificationId: '78'),
      );
      await handler.handleForegroundMessage(RemoteMessage(
        data: const {'type': 'friend_streak_invite'},
        notification: const RemoteNotification(body: 'x'),
      ));
      expect(notifier.calls, isEmpty);
    });

    test(
        'tap bookkeeping: dedupe write + read-one, then route (D-6)',
        () async {
      await handler.handleTap(
        _pushMessage(type: 'friend_streak_invite', notificationId: '79'),
      );
      // Read-one ran before the route.
      expect(order, ['readOne:79', 'route:79']);
      // The dedupe write landed: the poll copy is suppressed even
      // though nothing was ever posted locally for this id.
      expect(await surfacer.surfaceNew([_row(79, 'friend_streak_invite')]), 0);
      expect(notifier.calls, isEmpty);
    });

    test('tap with a failing read-one still routes', () async {
      final failingHandler = PushNotificationHandler(
        surfacer: surfacer,
        markReadOne: (id) async => throw StateError('offline'),
        onTapRoute: (id) => order.add('route:$id'),
      );
      await failingHandler.handleTap(
        _pushMessage(type: 'friend_request', notificationId: '80'),
      );
      expect(order, ['route:80']);
    });
  });
}
