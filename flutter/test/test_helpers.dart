import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/session_store.dart';

/// The asset an [Image] draws, looking through the [ResizeImage] that
/// cacheWidth / cacheHeight wrap around it. Null for non-asset images.
String? imageAssetName(Image image) {
  var provider = image.image;
  if (provider is ResizeImage) provider = provider.imageProvider;
  return provider is AssetImage ? provider.assetName : null;
}

/// [n] calendar days before [from], at the same wall-clock time
/// (A2 test health, Dec 2026 — the A1 test-side annex's shared fix).
/// Built by calendar construction, never `from.subtract(Duration(days:
/// n))`: elapsed 24 h steps land on the wrong calendar day across a
/// DST transition (America/Denver: after Mar 8 at 00:xx, after Nov 1
/// at 23:xx).
DateTime calendarDaysBefore(DateTime from, int n) => DateTime(
      from.year,
      from.month,
      from.day - n,
      from.hour,
      from.minute,
      from.second,
      from.millisecond,
      from.microsecond,
    );

/// Intraday gate harness (Dec 4, 2026): mock the Health Connect method
/// channel to fail fast with the same UNAVAILABLE [PlatformException]
/// the heart_sleep_capture harness throws (implementer deviation 2,
/// generalized). The Home score chain's background capture builds its
/// own service over the real channel, whose calls never answer in a
/// test harness; under the day-granular SEQUENTIAL spike-summary walk
/// those reads can only resolve by their per-window timeouts, leaving
/// timers pending past disposal. Fail-fast replies complete each read
/// immediately — the already-declared-unavailable-bridge world these
/// harnesses' probes model. Call from setUp; unregisters on tearDown.
void mockHealthConnectUnavailable() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(HealthConnectService.channelName);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    throw PlatformException(
      code: 'UNAVAILABLE',
      message: 'Health Connect unavailable in the test harness.',
    );
  });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}

/// CI regressions fix (Dec 10, 2026) — the Heart availability probe
/// harness for shell tests. Owner-gate revision (Dec 9, 2026) skips
/// HeartScreen's no-account cache warm, so a MainShell mounted with no
/// email now reaches `probeAvailability()` (bounded at
/// [HealthConnectService.readTimeout]) where it used to park forever
/// on that warm's storage read. The probe's first await is the
/// persisted-grant read on the secure-storage channel, which never
/// answers under the fake clock, so the probe's 30 s bound was left
/// pending at teardown.
///
/// Answers ONLY that read (`hc_granted_permissions`, the service's
/// persisted-grant key) with "nothing stored". Every other message on
/// the channel passes through to the unmocked platform messenger
/// exactly as before, so no other store in the tree (Home's history,
/// capture, and session reads) gets further than it did. Pair with
/// [mockHealthConnectUnavailable] so the probe's bridge call fails
/// fast too. Call from setUp; unregisters on tearDown.
void mockHcPersistedGrantUnset() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channelName = 'plugins.it_nomads.com/flutter_secure_storage';
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMessageHandler(channelName, (message) {
    final call = codec.decodeMethodCall(message);
    final args = call.arguments;
    if (call.method == 'read' &&
        args is Map &&
        args['key'] == 'hc_granted_permissions') {
      return Future<ByteData?>.value(codec.encodeSuccessEnvelope(null));
    }
    return messenger.delegate.send(channelName, message);
  });
  addTearDown(() => messenger.setMockMessageHandler(channelName, null));
}

/// HC Grant Hardening — builds the availability snapshot a screen
/// or repository load would have probed, for tests that used to
/// pass a bare connected flag. [granted] defaults to the full
/// required set (the old connected=true); pass an explicit set to
/// model a partial grant, or the empty set for not-granted.
HcAvailability fakeHcSnapshot({
  Set<String>? granted,
  bool serviceAvailable = true,
  HcReadProbeOutcome? stepsProbe,
  bool persistedConnected = true,
}) {
  final g = granted ?? HealthConnectService.requiredPermissions.toSet();
  return HcAvailability(
    serviceAvailable: serviceAvailable,
    grantedPermissions: g,
    bridgeErrorCode: null,
    stepsProbe: stepsProbe,
    persistedConnected: persistedConnected,
  );
}

/// In-memory stand-in for [SessionStore] so widget tests never touch
/// platform channels (flutter_secure_storage) or real credentials.
class FakeSessionStore extends SessionStore {
  int _generation = 0;
  String? token;
  String? refreshToken;
  String? email;

  /// VC 100134 — the persisted verified flag. Null = absent =
  /// verified (grandfathering), exactly like the real store.
  bool? emailVerified;

  /// The persisted server account ID (RevenueCat plumbing).
  /// Written only when the caller carries one, exactly like the
  /// real store.
  String? userId;

  @override
  Future<T> withCredentials<T>(Future<T> Function(int?) action) =>
      action(_generation);

  @override
  Future<bool> clearIfRejected(int generation, String refreshToken) async {
    if (generation != _generation || refreshToken != this.refreshToken) {
      return false;
    }
    return clear(expectedGeneration: generation);
  }

  @override
  Future<void> saveSession({
    required String token,
    required String refreshToken,
    required String email,
    bool? emailVerified,
    String? userId,
  }) async {
    _generation++;
    this.token = token;
    this.refreshToken = refreshToken;
    this.email = email;
    // A null flag leaves a stored flag untouched (refresh path).
    if (emailVerified != null) this.emailVerified = emailVerified;
    if (userId != null && userId.isNotEmpty) this.userId = userId;
  }

  @override
  Future<String?> readUserId() async => userId;

  @override
  Future<void> saveEmailVerified(bool verified) async {
    emailVerified = verified;
  }

  @override
  Future<bool> saveVerifiedEmailIfCurrent({
    required int generation,
    required String token,
  }) async {
    if (generation != _generation || this.token != token) return false;
    emailVerified = true;
    return true;
  }

  @override
  Future<bool?> readEmailVerified() async => emailVerified;

  @override
  Future<bool> saveRotatedTokensIfCurrent({
    required int generation,
    required String token,
    required String refreshToken,
  }) async {
    if (generation != _generation) return false;
    this.token = token;
    this.refreshToken = refreshToken;
    return true;
  }

  @override
  Future<String?> readToken() async => token;

  @override
  Future<String?> readRefreshToken() async => refreshToken;

  @override
  Future<String?> readEmail() async => email;

  @override
  Future<int> teardownGeneration() async => _generation;

  @override
  Future<bool> clear({int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) {
      return false;
    }
    token = null;
    refreshToken = null;
    email = null;
    emailVerified = null;
    userId = null;
    return true;
  }
}

/// Round 30 — in-memory [ReminderNotificationService] so Settings
/// widget tests never touch the notifications plugin. Records every
/// scheduled id so tests can assert the schedule state.
class FakeReminderNotificationService implements ReminderNotificationService {
  bool enabled;
  bool grantOnRequest;
  bool exact = true;
  int requestCount = 0;

  /// Fix round (Juno F1) — ordered record of the permission-gate
  /// calls (`canScheduleExact`, `requestNotificationsPermission`,
  /// `requestExactAlarmsPermission`, `areNotificationsEnabled`) so
  /// tests can assert the gate's call order.
  final List<String> calls = [];
  final Map<int, String> daily = {};

  /// Per-id title/body/channelId recorded by [scheduleDaily], so
  /// tests can assert the exact notification copy and channel
  /// without changing the existing [daily] ('$hour:$minute')
  /// behaviour other tests depend on.
  final Map<int, ({String title, String body, String channelId})>
      dailyDetails = {};
  final Map<int, DateTime> once = {};
  final Map<int, String> weekly = {};

  /// Per-id record of [scheduleStreakCountdownOnce] calls (fire
  /// time, chronometer target, and the exact copy/channel), so
  /// tests can assert the countdown's configuration without a
  /// platform plugin.
  final Map<
      int,
      ({
        DateTime when,
        DateTime countdownTo,
        String title,
        String body,
        String channelId,
        String channelName,
        String channelDescription,
        bool highImportance,
      })> countdown = {};
  final List<int> cancelled = [];

  FakeReminderNotificationService(
      {this.enabled = true, this.grantOnRequest = true});

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> areNotificationsEnabled() async {
    calls.add('areNotificationsEnabled');
    return enabled;
  }

  @override
  Future<bool> requestNotificationsPermission() async {
    calls.add('requestNotificationsPermission');
    requestCount++;
    enabled = grantOnRequest;
    return enabled;
  }

  @override
  Future<bool> canScheduleExact() async {
    calls.add('canScheduleExact');
    return exact;
  }

  @override
  Future<void> requestExactAlarmsPermission() async {
    calls.add('requestExactAlarmsPermission');
    exact = true;
  }

  @override
  Future<void> scheduleDaily({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required int hour,
    required int minute,
    required bool highImportance,
  }) async {
    daily[id] = '$hour:$minute';
    dailyDetails[id] = (title: title, body: body, channelId: channelId);
  }

  @override
  Future<void> scheduleOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required DateTime when,
    required bool highImportance,
  }) async {
    once[id] = when;
  }

  @override
  Future<void> scheduleWeekly({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required int weekday,
    required int hour,
    required int minute,
    required bool highImportance,
  }) async {
    weekly[id] = '$weekday $hour:$minute';
  }

  @override
  Future<void> scheduleStreakCountdownOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String channelDescription,
    required DateTime when,
    required DateTime countdownTo,
    required bool highImportance,
  }) async {
    countdown[id] = (
      when: when,
      countdownTo: countdownTo,
      title: title,
      body: body,
      channelId: channelId,
      channelName: channelName,
      channelDescription: channelDescription,
      highImportance: highImportance,
    );
  }

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
    daily.remove(id);
    dailyDetails.remove(id);
    once.remove(id);
    weekly.remove(id);
    countdown.remove(id);
  }

  /// Every id this fake currently holds as scheduled — the
  /// pending set the verify-and-heal read-back compares against.
  @override
  Future<List<int>> pendingRequests() async {
    return <int>{
      ...daily.keys,
      ...once.keys,
      ...weekly.keys,
      ...countdown.keys,
    }.toList()
      ..sort();
  }
}
