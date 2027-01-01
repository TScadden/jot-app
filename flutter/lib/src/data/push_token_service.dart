import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'friend_notification_surfacer.dart';
import 'tabs_backend.dart';

/// Push notifications infrastructure (Dec 3, 2026) — the client
/// half of FCM delivery for friend events.
///
/// Shape (ACCEPTANCE D-5/D-6/D-8):
/// - The server sends ONE notification+data message per friend
///   notification row. Backgrounded/closed, the SYSTEM renders
///   the tray push on the existing `friend_notifications` channel
///   (manifest default-channel metadata); foreground, [PushNotificationHandler]
///   feeds the arrival into [FriendNotificationSurfacer]'s shared
///   copy/dedupe/post path; a tap runs the bookkeeping (dedupe
///   write + per-id read) and routes to Community.
/// - [PushTokenService] owns the device-token lifecycle: register
///   on login AND on session restore, re-register on token
///   refresh, unregister + delete on logout. Registration proceeds
///   regardless of POST_NOTIFICATIONS state (display is the OS's
///   gate, D-8) and is failure-silent with retry at next start —
///   it never blocks login or Home.
/// - Firebase init is guarded ([PushBootstrap.initialize]): any
///   Firebase failure degrades the app to the pre-push poll-only
///   behavior and can never wedge startup — the same failure
///   posture as the notification bootstrap.

/// The top-level background message handler. Near-no-op BY DESIGN
/// under the notification+data message choice: the system renders
/// background/closed pushes itself, so there is nothing to post
/// here — the handler exists so background DATA deliveries have a
/// lawful home and future data messages don't silently drop. It
/// must stay top-level (the plugin registers it in a background
/// isolate by entry-point name).
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (TabsEnvironment.isStaging) return;
  try {
    await Firebase.initializeApp();
  } catch (_) {
    // Nothing to do: the system already rendered the push.
  }
}

/// The token operations the lifecycle needs, abstracted so tests
/// can drive the service with a fake (no Firebase app, no platform
/// channels).
abstract class PushTokenSource {
  Future<String?> getToken();
  Stream<String> get onTokenRefresh;
  Future<void> deleteToken();
}

/// The production [PushTokenSource] over [FirebaseMessaging].
/// The token trio below is the lifecycle the contract names
/// (INVENTORY §5: getToken / onTokenRefresh / deleteToken);
/// firebase_messaging 17 deprecates them toward a registration
/// API whose semantics differ, so they are pinned deliberately.
class FirebasePushTokenSource implements PushTokenSource {
  @override
  // ignore: deprecated_member_use
  Future<String?> getToken() => FirebaseMessaging.instance.getToken();

  @override
  Stream<String> get onTokenRefresh =>
      // ignore: deprecated_member_use
      FirebaseMessaging.instance.onTokenRefresh;

  @override
  // ignore: deprecated_member_use
  Future<void> deleteToken() => FirebaseMessaging.instance.deleteToken();
}

/// The device-token lifecycle (see the file doc). Construct via
/// [PushTokenService.instance] in the app; tests inject a fake
/// source + recording backend callbacks.
class PushTokenService {
  /// Ship marker (D-9): the executed literal the shipped-binary
  /// grep requires in both AABs. Referenced by the registration
  /// log line below so it survives into the shipped binary.
  static const String buildMarker = 'fcm_push_v1';

  final PushTokenSource _source;
  final Future<bool> Function(String token) _registerToken;
  final Future<bool> Function(String token) _unregisterToken;

  StreamSubscription<String>? _refreshSubscription;
  String? _currentToken;

  PushTokenService({
    required this._source,
    required this._registerToken,
    required this._unregisterToken,
  });

  /// The app-wide production service, bound to a real backend.
  static final PushTokenService instance = PushTokenService._production();

  factory PushTokenService._production() {
    final backend = TabsBackend();
    return PushTokenService(
      source: FirebasePushTokenSource(),
      registerToken: backend.registerPushToken,
      unregisterToken: backend.unregisterPushToken,
    );
  }

  /// Registers the current device token with the signed-in
  /// account. Called on login, on registration, and on session
  /// restore at app start. Also arms the token-refresh listener
  /// (once) so a rotated token re-registers without a restart.
  /// NEVER throws and never blocks the caller.
  Future<void> registerCurrentToken() async {
    if (TabsEnvironment.isStaging) return;
    _ensureRefreshListener();
    try {
      final token = await _source.getToken();
      if (token == null || token.isEmpty) return;
      _currentToken = token;
      await _postToken(token);
    } catch (_) {
      // Failure-silent: retried at the next app start (the
      // session-restore call) or the next refresh event.
    }
  }

  /// Unregisters on logout, in the only safe order: the server
  /// DELETE runs FIRST (it is an authed call — the session must
  /// still exist), then the local token is deleted so this device
  /// stops receiving the prior account's pushes even if the
  /// server call failed. NEVER throws.
  Future<void> unregisterCurrentToken() async {
    if (TabsEnvironment.isStaging) return;
    try {
      final token = _currentToken ?? await _source.getToken();
      if (token != null && token.isNotEmpty) {
        try {
          await _unregisterToken(token);
        } catch (_) {
          // Best-effort: the local delete below still runs, and
          // the server prunes dead tokens on FCM's verdicts.
        }
      }
    } catch (_) {
      // Fall through to the local delete.
    }
    try {
      await _source.deleteToken();
    } catch (_) {}
    _currentToken = null;
  }

  void _ensureRefreshListener() {
    if (_refreshSubscription != null) return;
    try {
      _refreshSubscription = _source.onTokenRefresh.listen((token) {
        if (token.isEmpty) return;
        _currentToken = token;
        unawaited(_postToken(token));
      });
    } catch (_) {
      // No listener this run; the next start re-registers.
    }
  }

  Future<void> _postToken(String token) async {
    try {
      final ok = await _registerToken(token);
      debugPrint('[$buildMarker] token registration ok=$ok');
    } catch (_) {
      // Failure-silent (see registerCurrentToken).
    }
  }

  /// Releases the refresh listener. The production singleton lives
  /// for the app's lifetime and is never disposed; tests dispose
  /// their own instances.
  void dispose() {
    unawaited(_refreshSubscription?.cancel());
    _refreshSubscription = null;
  }
}

/// Routes FCM arrivals: foreground messages into the surfacer,
/// taps through the D-6 bookkeeping into the Community route.
/// Constructed by the app flow with the production surfacer; tests
/// inject a surfacer over fakes + recording callbacks.
class PushNotificationHandler {
  final FriendNotificationSurfacer _surfacer;
  final Future<bool> Function(int notificationId) _markReadOne;
  final void Function(int notificationId) _onTapRoute;
  final void Function(int? year)? _onWrappedTap;

  PushNotificationHandler({
    required this._surfacer,
    required this._markReadOne,
    required this._onTapRoute,
    this._onWrappedTap,
  });

  /// The server's Tabs Wrapped push type (jot-server
  /// wrappedTick.js, J-13 copy; J-9 data payload = type + year).
  static const String wrappedReadyType = 'wrapped_ready';

  /// The Wrapped year carried in a wrapped_ready data payload
  /// (`year`, a string per J-9), or null when absent/unparseable.
  static int? wrappedYearOf(RemoteMessage message) {
    final raw = message.data['year'];
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }

  /// The server notification id carried in the message's data
  /// payload (`notification_id`), or null when absent/unparseable.
  /// Payload hygiene (D-1): the data part carries ids + type only.
  static int? notificationIdOf(RemoteMessage message) {
    final raw = message.data['notification_id'];
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }

  /// Foreground arrival (D-5): feed the surfacer's shared path —
  /// Juno title from the surfacer's table, body from the message's
  /// notification part (the server row's own message), shared
  /// dedupe set, so the later Community poll posts nothing for
  /// this id. NEVER throws.
  Future<void> handleForegroundMessage(RemoteMessage message) async {
    try {
      final id = notificationIdOf(message);
      if (id == null) return;
      final type = message.data['type']?.toString() ?? '';
      final body = message.notification?.body ?? '';
      await _surfacer.surfacePush(id: id, type: type, body: body);
    } catch (_) {
      // The poll path remains the backstop for this row.
    }
  }

  /// Push tap (D-6), in order: (1) write the id into the shared
  /// dedupe set, (2) mark the row read server-side via read-one,
  /// (3) route — a wrapped_ready tap to the Wrapped viewer (via
  /// [_onWrappedTap]), every other type to Community. Bookkeeping
  /// failures never block the route — the Community panel's
  /// all-read is the backstop.
  Future<void> handleTap(RemoteMessage message) async {
    final id = notificationIdOf(message);
    if (id != null) {
      await _surfacer.markSurfaced(id);
      try {
        await _markReadOne(id);
      } catch (_) {}
    }
    final onWrappedTap = _onWrappedTap;
    if (onWrappedTap != null &&
        message.data['type']?.toString() == wrappedReadyType) {
      onWrappedTap(wrappedYearOf(message));
      return;
    }
    _onTapRoute(id ?? 0);
  }
}

/// The guarded Firebase bootstrap (INVENTORY §5 item 3): init +
/// background-handler registration. Any failure returns false and
/// the app runs exactly as it did before push existed.
abstract final class PushBootstrap {
  static Future<bool> initialize() async {
    if (TabsEnvironment.isStaging) return false;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Whether a Firebase app is live in this process — the gate the
  /// message wiring checks before touching FirebaseMessaging.
  static bool get isAvailable {
    if (TabsEnvironment.isStaging) return false;
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}
