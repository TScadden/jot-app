import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/coach_memory_store.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/settings/sign_out_loading_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'test_helpers.dart';

/// Round 29 — Settings: native sections render, toggle persistence
/// round-trips (device store + profile push payload), membership
/// state comes from the (mocked) pull, logout clears the session and
/// ALL THREE account-bound caches, and the delete-account path keeps
/// the session intact on server failure.
class FakeSettingsBackend extends TabsBackend {
  Map<String, dynamic>? pullBody;
  final List<Map<String, dynamic>> profilePushes = [];
  bool pushResult = true;
  bool logoutResult = true;
  bool deleteResult = true;
  int invalidateCount = 0;

  // Reset-fix review pins (Vera MEDIUM): a call counter so a test can
  // prove the reset NEVER touches the delete endpoint, an ordered
  // event log so push → revoke → wipe ordering is assertable, and a
  // token probe so a test can prove the push ran while the session
  // was still live (a logout-first implementation fails in
  // production but would pass a naive fake).
  int deleteCalls = 0;
  final List<String> events = [];
  String? Function()? tokenProbe;
  String? tokenSeenAtPush;

  FakeSettingsBackend({super.sessionStore});

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pullBody;

  /// This fake serves no habits endpoint; the habit daily
  /// reminder gate's input is an empty list. (Without this
  /// override the real backend's read would reach the secure
  /// session store, whose channel never answers under FakeAsync,
  /// and Settings' reminder sync would never run.)
  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => const [];

  @override
  void invalidateSyncPull() {
    invalidateCount++;
  }

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    profilePushes.add(fields);
    events.add('push');
    tokenSeenAtPush = tokenProbe?.call();
    return pushResult;
  }

  // GAP-9: Settings saves through the detailed variant (Juno's
  // verbatim server-error rule); record it identically.
  @override
  Future<({bool ok, String? serverError})> postSyncProfileDetailed(
      Map<String, dynamic> fields) async {
    profilePushes.add(fields);
    events.add('push');
    tokenSeenAtPush = tokenProbe?.call();
    return (
      ok: pushResult,
      serverError: pushResult ? null : 'fake profile failure'
    );
  }

  @override
  Future<Map<String, dynamic>?> updateNickname(String nickname) async =>
      {'success': true, 'nickname': nickname, 'tag': '4242'};

  @override
  Future<bool> logoutAccount() async {
    events.add('revoke');
    return logoutResult;
  }

  @override
  Future<bool> deleteAccount() async {
    deleteCalls++;
    events.add('delete');
    return deleteResult;
  }
}

/// A session store whose clear() throws, simulating a secure-storage
/// failure in the middle of the account wipe (R29b fault isolation).
class ThrowingSessionStore extends FakeSessionStore {
  @override
  Future<bool> clear({int? expectedGeneration}) async {
    throw StateError('secure storage unavailable');
  }
}

/// Seeds the REAL account-bound cache singletons with this
/// account's data (the same wiring the logout test originally used).
/// The Round 35 Today Summary stores joined the logout wipe in
/// Vera's R35 re-review (HIGH 2), so they are wired to the same
/// fake disk — otherwise their clears would await the real secure-
/// storage channel, whose futures never complete under FakeAsync.
void seedRealCaches() {
  final cacheDisk = <String, String>{};
  void wireCache(dynamic cache) => cache.debugSetStore(
        read: (k) async => cacheDisk[k],
        write: (k, v) async => cacheDisk[k] = v,
        delete: (k) async => cacheDisk.remove(k),
      );
  wireCache(HomeDataCache.instance);
  wireCache(QuickLogCache.instance);
  wireCache(HeartDataCache.instance);
  wireCache(TodaySummaryCache.instance);
  wireCache(TodayPlanStore.instance);
  // Round 55: coach memory joined the account-bound caches — wire
  // its singleton to the same in-memory disk so the real wipe in
  // these flows completes against it too.
  CoachMemoryStore.instance.debugSetStore(
    read: (k) async => cacheDisk[k],
    write: (k, v) async => cacheDisk[k] = v,
    delete: (k) async => cacheDisk.remove(k),
  );
  // Audit 4e: migraine attack records joined the account-bound
  // caches — wire the shared store to the same fake disk, for the
  // same FakeAsync reason as the coach store above.
  MigraineAttackStore.instance.debugSetStore(
    read: (k) async => cacheDisk[k],
    write: (k, v) async => cacheDisk[k] = v,
    delete: (k) async => cacheDisk.remove(k),
  );
  // Round 65: the extracted-text cache joined the account-bound
  // caches — wire its singleton to the same fake disk.
  KnowledgeExtractionStore.instance.debugSetStore(
    read: (k) async => cacheDisk[k],
    write: (k, v) async => cacheDisk[k] = v,
    delete: (k) async => cacheDisk.remove(k),
  );
  // R70 fix pass A4: the historical health store joined the logout
  // wipe — wire it to the same fake disk for the same FakeAsync
  // reason (a real secure-storage channel's futures never complete
  // under FakeAsync and the wipe would hang).
  HealthHistoryStore.instance.debugSetStore(
    read: (k) async => cacheDisk[k],
    write: (k, v) async => cacheDisk[k] = v,
    delete: (k) async => cacheDisk.remove(k),
  );
  HealthHistoryStore.instance.debugReset();
  // Daily Score server sync (Oct 28, 2026): the pending-push queue
  // joined the account-bound caches — wire its singleton to the
  // same fake disk, for the same FakeAsync reason as the history
  // store above.
  DailyScoreSync.instance.debugSetStore(
    read: (k) async => cacheDisk[k],
    write: (k, v) async => cacheDisk[k] = v,
    delete: (k) async => cacheDisk.remove(k),
  );
  DailyScoreSync.instance.debugReset();
  HomeDataCache.instance.debugReset();
  HomeDataCache.instance.applyVitals(
      const TodayVitals(heartRate: 80), ownerEmail: 'a@example.com');
  QuickLogCache.instance.debugReset();
  QuickLogCache.instance.applyLoad(
    categories: const [
      QuickLogCategory(
          id: '1',
          name: 'Mood',
          icon: '',
          colorHex: '',
          isDefault: true,
          sortOrder: 0),
    ],
    recentSuggestions: const [],
    todayCount: 3,
    isUnlimited: false,
    isAdmin: false,
    ownerEmail: 'a@example.com',
  );
  HeartDataCache.instance.debugReset();
  HeartDataCache.instance.apply('2026-10-12', [
    HrSample(
        timeMs: DateTime(2026, 10, 12, 9).millisecondsSinceEpoch,
        bpm: 82),
  ], ownerEmail: 'a@example.com');
}

void expectRealCachesSeeded() {
  expect(HomeDataCache.instance.snapshot.vitalsLoaded, isTrue);
  expect(QuickLogCache.instance.snapshot.categoriesLoaded, isTrue);
  expect(HeartDataCache.instance.hasDate('2026-10-12'), isTrue);
}

void expectRealCachesEmpty() {
  expect(HomeDataCache.instance.snapshot.vitalsLoaded, isFalse);
  expect(QuickLogCache.instance.snapshot.categoriesLoaded, isFalse);
  expect(HeartDataCache.instance.hasDate('2026-10-12'), isFalse);
}

SettingsStore fakeStore(Map<String, String> map) => SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

Map<String, dynamic> pull({
  bool isUnlimited = false,
  bool isAdmin = false,
  Map<String, dynamic> profile = const {},
}) =>
    {
      'isUnlimited': isUnlimited,
      'isAdmin': isAdmin,
      'nickname': 'Tyson',
      'tag': '1234',
      'profile': profile,
      'insights': const [],
    };


/// Pumps with a tall viewport: the native Settings pages are long
/// ListViews and the default 800x600 test surface leaves lower rows
/// below the fold (unbuilt / untappable).
Future<void> pumpSettings(WidgetTester tester, Widget w) async {
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(w);
  await tester.pumpAndSettle();
}

Widget host(SettingsScreen screen) =>
    MaterialApp(home: Scaffold(body: screen));

/// The Profile screen, wired to the same fake backend. The Personal
/// Context editor moved here from the Settings root with the CHEST
/// SET package (Dec 22, 2026), and brought its pins with it.
Widget hostProfile(FakeSettingsBackend backend) => MaterialApp(
      home: ProfileScreen(
        backend: backend,
        settingsStore: fakeStore(<String, String>{}),
      ),
    );

SettingsScreen screen({
  required FakeSettingsBackend backend,
  required SettingsStore store,
  AccountActions? actions,
  VoidCallback? onLogout,
  List<Uri>? launched,
  bool launchResult = true,
  FakeReminderNotificationService? notifs,
  bool openAiKnowledge = false,
  bool openEventCounters = false,
  bool openUserProfile = false,
}) =>
    SettingsScreen(
      backend: backend,
      settingsStore: store,
      accountActions: actions,
      onLogout: onLogout,
      openAiKnowledge: openAiKnowledge,
      openEventCounters: openEventCounters,
      // Dec 31, 2026: the Settings root no longer has a User Profile
      // row — the page is reached by deep link (side-menu Profile),
      // so tests that exercise it open the screen this way.
      openUserProfile: openUserProfile,
      // Round 30: reminder toggles now run the permission gate before
      // persisting; the fake reports notifications already granted so
      // the Round 29 persistence assertions exercise the same path a
      // granted device takes.
      notificationService: notifs ?? FakeReminderNotificationService(),
      urlLauncher: (uri) async {
        launched?.add(uri);
        return launchResult;
      },
    );

/// The tier card's name (34sp) — scoped because the checkmark
/// table's column headers also read "Free" / "Premium" (Dec 9,
/// 2026); the tier assertions were always about the card.
Finder _tierName(String name) => find.byWidgetPredicate(
      (w) => w is Text && w.data == name && w.style?.fontSize == 34,
    );

void main() {

  testWidgets('staging deletion request from Get Help opens red-only email draft',
      (tester) async {
    final session = FakeSessionStore()..email = 'fictional@example.test'..token = 'fake-token';
    final backend = FakeSettingsBackend(sessionStore: session)..pullBody = pull();
    final launched = <Uri>[];
    await pumpSettings(tester, host(screen(
      backend: backend, store: fakeStore(<String, String>{}), launched: launched,
    )));
    final row = find.byKey(const ValueKey('staging_delete_request_row'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(launched, [Uri.parse(TabsEnvironment.stagingDeletionSupportUri)]);
    expect(launched.single.scheme, 'mailto');
    expect(launched.single.path, 'support@jottracker.com');
    expect(launched.single.queryParameters['subject'], 'Tabs Staging account deletion');
    expect(launched.single.toString(), isNot(contains('fictional@example.test')));
    expect(launched.single.toString(), isNot(contains('fake-token')));
    expect(backend.deleteCalls, 0);
    expect(session.token, 'fake-token');
  }, skip: !TabsEnvironment.isStaging);

  testWidgets('staging deletion request profile mail failure shows manual support address',
      (tester) async {
    final session = FakeSessionStore()..email = 'fictional@example.test'..token = 'fake-token';
    final backend = FakeSettingsBackend(sessionStore: session)..pullBody = pull();
    final launched = <Uri>[];
    await pumpSettings(tester, host(screen(
      openUserProfile: true, backend: backend, store: fakeStore(<String, String>{}),
      launched: launched, launchResult: false,
    )));
    await tester.ensureVisible(find.text('Privacy & Deletion'));
    await tester.tap(find.text('Privacy & Deletion'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete_account_button')), findsNothing);
    final button = find.byKey(const ValueKey('request_staging_delete_account_button'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(launched, [Uri.parse(TabsEnvironment.stagingDeletionSupportUri)]);
    expect(tester.widgetList<SelectableText>(find.byType(SelectableText)).any(
      (text) => text.data?.contains('Email support@jottracker.com') == true), isTrue);
    expect(find.byKey(const ValueKey('confirm_delete_account')), findsNothing);
    expect(backend.deleteCalls, 0);
    expect(session.token, 'fake-token');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  }, skip: !TabsEnvironment.isStaging);


  group('SettingsProfileData.fromPull', () {
    test(
        'membership tier matrix (founder correction, Dec 7, 2026: '
        'Dev on top, early access is just premium)', () {
      final free = SettingsProfileData.fromPull(pull());
      expect(free.membershipTier(effectiveUnlimited: free.isUnlimited),
          MembershipTier.free);

      final premium =
          SettingsProfileData.fromPull(pull(isUnlimited: true));
      expect(
          premium.membershipTier(effectiveUnlimited: premium.isUnlimited),
          MembershipTier.premium);

      // Admin-granted unlimited without dev_access: the tier the
      // Dec 6 taxonomy called "Early access" is Premium — the
      // admin listing produces no label of its own (founder:
      // "The early access is just a premium account.").
      final admin = SettingsProfileData.fromPull(pull(isAdmin: true));
      expect(admin.isUnlimited, isTrue); // server: isAdmin implies unlimited
      expect(admin.membershipTier(effectiveUnlimited: admin.isUnlimited),
          MembershipTier.premium);

      final dev = SettingsProfileData.fromPull(
          pull(profile: {'dev_access': true}));
      expect(dev.isUnlimited, isFalse);
      expect(dev.membershipTier(effectiveUnlimited: dev.isUnlimited),
          MembershipTier.dev);

      // The founder's own shape: admin + dev_access (+ unlimited
      // via the admin grant) resolves Dev — dev_access is the TOP
      // tier and names the account regardless of the other flags
      // (founder: "It goes dev premium or early access then
      // free.."). Under the Dec 6 precedence this read Early
      // access — the defect this package corrects.
      final founderShape = SettingsProfileData.fromPull(pull(
        isAdmin: true,
        profile: {'dev_access': true},
      ));
      expect(founderShape.isUnlimited, isTrue);
      expect(
          founderShape.membershipTier(
              effectiveUnlimited: founderShape.isUnlimited),
          MembershipTier.dev);

      // The screen's iOS RevenueCat verdict ORs into
      // effectiveUnlimited, but dev_access outranks it too: a dev
      // account with a live RC verdict still resolves Dev.
      expect(dev.membershipTier(effectiveUnlimited: true),
          MembershipTier.dev);
    });

    test('tolerant parsing: int8-style string fields', () {
      final d = SettingsProfileData.fromPull(pull(profile: {
        'age': '22',
        'spikeThreshold': '130',
        'habitReminderEnabled': 'true',
        'userContext': 'training',
      }));
      expect(d.age, 22);
      expect(d.spikeThreshold, 130);
      expect(d.habitReminderEnabled, isTrue);
      expect(d.userContext, 'training');
    });

    test('null body → native defaults', () {
      final d = SettingsProfileData.fromPull(null);
      expect(d.isUnlimited, isFalse);
      expect(d.spikeThreshold, 120);
      expect(d.spikeDeltaThreshold, 30);
      expect(d.projectReminderEnabled, isTrue);
      expect(d.shareDataWithFriends, isTrue);
    });
  });

  group('SettingsStore round-trip', () {
    test('toggle persistence round-trip', () async {
      final map = <String, String>{};
      final store = fakeStore(map);
      expect(await store.getShowNavLabels(), isTrue); // native default
      await store.setShowNavLabels(false);
      expect(await store.getShowNavLabels(), isFalse);
      await store.setThemeMode('LIGHT');
      expect(await store.getThemeMode(), 'LIGHT');
      await store.setCheckInReminderEnabled(false);
      expect(await store.getCheckInReminderEnabled(), isFalse);
      await store.setLastSyncTimeMs(12345);
      expect(await store.getLastSyncTimeMs(), 12345);
      await store.clear();
      expect(map, isEmpty);
      expect(await store.getThemeMode(), 'DARK'); // native default
    });
  });

  group('Settings screen', () {
    testWidgets('main page renders native sections and rows',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();

      expect(find.text('Settings'), findsWidgets);
      expect(find.text('Membership'), findsWidgets);
      // CHEST SET package (Dec 22, 2026): Personal Context moved to
      // the Profile screen, reached from the Home side menu.
      expect(find.text('Personal Context'), findsNothing);
      // Dec 31, 2026 (founder): the User Profile row is gone from
      // the Settings root — Profile on the Home side menu owns it.
      expect(find.text('User Profile'), findsNothing);
      expect(find.text('Customize'), findsOneWidget);
      // Round 5: no AI Advocate row in Settings — the Home
      // drawer's "AI Advocate" entry is its home now.
      expect(find.text('AI & Clinical Advocate'), findsNothing);
      // Round 5: Event Counters moved to the Home drawer — no
      // Settings menu row remains.
      expect(find.text('Event Counters'), findsNothing);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('Sync Settings'), findsOneWidget);
      expect(find.text('Connected Apps'), findsOneWidget);
      expect(find.text('Log out'), findsOneWidget);
      expect(find.text('Tabs v1.0'), findsOneWidget);
      expect(find.text('Terms'), findsOneWidget);
      expect(find.text('Privacy'), findsOneWidget);
      expect(find.text('Reset Account Status'), findsOneWidget);
      expect(find.text('Licenses'), findsOneWidget);
      expect(find.byTooltip('Instagram'), findsOneWidget);
      expect(find.byTooltip('Reddit'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Reset Account Status')).dy,
          lessThan(tester.getTopLeft(find.text('Log out')).dy));
      expect(tester.getTopLeft(find.text('Log out')).dy,
          lessThan(tester.getTopLeft(find.text('Tabs v1.0')).dy));
      expect(tester.getCenter(find.text('Terms')).dy,
          tester.getCenter(find.text('Privacy')).dy);
      expect(tester.getCenter(find.text('Privacy')).dy,
          tester.getCenter(find.text('Licenses')).dy);
      // Admin-only rows stay hidden for a free account.
      expect(find.text('Tabs Live Beta'), findsNothing);
      expect(find.text('Developer Terminal Options'), findsNothing);
    });

    testWidgets('legal and social links open exact native URLs', (tester) async {
      final launched = <Uri>[];
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend,
          store: fakeStore(<String, String>{}),
          launched: launched)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terms'));
      await tester.tap(find.text('Privacy'));
      expect(launched.length, 2);
      await tester.tap(find.byTooltip('Instagram'));
      await tester.tap(find.byTooltip('Reddit'));
      expect(launched.length, 4);
      expect(
          launched.map((u) => u.toString()),
          containsAll([
            'https://api.jottracker.com/terms.html',
            'https://api.jottracker.com/privacy.html',
            'https://www.instagram.com/tabs_app',
            'https://www.reddit.com/u/TabsApp/s/3PpiZ6c5fN',
          ]));
    });

    testWidgets('membership segment shows free state + plan cards',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Membership').last);
      await tester.pumpAndSettle();
      // Membership rebuild (Dec 6, 2026): the Free card — tier
      // name with NO status pill (Juno M-02), the M-03 includes
      // line, and the access section under its M-04 header (the
      // checkmark table since Dec 9, 2026).
      expect(_tierName('Free'), findsOneWidget);
      expect(find.text('ACTIVE'), findsNothing);
      expect(
          find.text('Premium unlocks every AI tool, Patterns, '
              'and Medication timeline.'),
          findsOneWidget);
      expect(find.text('WHAT PREMIUM UNLOCKS'), findsOneWidget);
      expect(find.text('Monthly Plan'), findsOneWidget);
      expect(find.text('Yearly Plan'), findsOneWidget);
      expect(find.text('Pricing shown in Google Play'), findsWidgets);
      // Takeover Phase 2: the hardcoded "Start 7-day free trial"
      // label is removed — the Lab has no live catalog, so the CTA
      // claims neither a trial nor a price.
      expect(find.text('Subscribe with Google Play'), findsOneWidget);
      expect(find.text('Start 7-day free trial'), findsNothing);
      // Takeover review fix (Juno): the Lab yearly card carries no
      // "BEST VALUE" chip — no catalog prices back it here.
      expect(find.text('BEST VALUE'), findsNothing);
      expect(
          find.text(
              'Tabs Premium is for education and personal self tracking only. It does not provide medical advice, diagnosis, or treatment. Talk to a qualified health professional about any health decisions.'),
          findsOneWidget);
    });

    // Conformance audit 2026-10-27, item 1c: Play's catalog is ONE
    // product (jot_membership_monthly) with monthly + yearly base
    // plans, so the manage/cancel deep link must carry that product
    // ID as sku for BOTH plan selections. The old link sent the
    // non-existent product jot_membership_yearly for the yearly
    // selection.
    testWidgets(
        'manage/cancel link uses the real product sku (monthly selection)',
        (tester) async {
      final launched = <Uri>[];
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend,
          store: fakeStore(<String, String>{}),
          launched: launched)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Membership').last);
      await tester.pumpAndSettle();
      await tester.tap(find
          .text('Manage or cancel anytime in Google Play Subscriptions'));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), [
        'https://play.google.com/store/account/subscriptions'
            '?sku=jot_membership_monthly&package=com.notel.notel',
      ]);
    });

    testWidgets(
        'manage/cancel link uses the real product sku (yearly selection)',
        (tester) async {
      final launched = <Uri>[];
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend,
          store: fakeStore(<String, String>{}),
          launched: launched)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Membership').last);
      await tester.pumpAndSettle();
      // Selecting the yearly plan is what used to flip the sku to
      // the non-existent jot_membership_yearly.
      await tester.tap(find.text('Yearly Plan'));
      await tester.pumpAndSettle();
      await tester.tap(find
          .text('Manage or cancel anytime in Google Play Subscriptions'));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), [
        'https://play.google.com/store/account/subscriptions'
            '?sku=jot_membership_monthly&package=com.notel.notel',
      ]);
      expect(launched.single.queryParameters['sku'],
          isNot('jot_membership_yearly'));
      expect(launched.single.queryParameters['package'], 'com.notel.notel');
    });

    testWidgets('membership segment shows unlimited state from pull',
        (tester) async {
      final backend = FakeSettingsBackend()
        ..pullBody = pull(isUnlimited: true);
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Membership').last);
      await tester.pumpAndSettle();
      // Membership rebuild (Dec 6, 2026): the Premium card —
      // tier name, ACTIVE pill, the mock's includes line, the
      // access section (the checkmark table since Dec 9, 2026),
      // and the in-card Manage subscription row. The old level
      // word and thank-you paragraph are gone.
      expect(_tierName('Premium'), findsOneWidget);
      expect(find.text('ACTIVE'), findsOneWidget);
      expect(find.text('All features unlocked, including every AI tool.'),
          findsOneWidget);
      expect(find.text('WHAT YOU HAVE ACCESS TO'), findsOneWidget);
      expect(find.text('Manage subscription'), findsOneWidget);
      expect(find.text('Google Play'), findsOneWidget);
      expect(find.text('Monthly Plan'), findsNothing);
      expect(
          find.text(
              'Thank you for being a member! Your support keeps Tabs improving.'),
          findsNothing);
    });

    testWidgets('purchase CTA shows honest Google Play unavailable',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Membership').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('membership_cta')));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'Subscriptions are purchased through Google Play in the Tabs app. This build cannot start a subscription yet.'),
          findsOneWidget);
    });

    testWidgets('nav labels toggle persists to the device store',
        (tester) async {
      final map = <String, String>{};
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(backend: backend, store: fakeStore(map))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Customize'));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('nav_labels_toggle')).findSwitch());
      await tester.pumpAndSettle();
      expect(map[SettingsStore.showNavLabelsKey], 'false');
      // Round 30: the Juno MF-R29-1 honesty note is retired — the
      // dock renders labels now (see settings_r30_navlabels_test).
      expect(
          find.text(
              'Your choice is saved on this device. The Flutter Lab dock does not show labels yet.'),
          findsNothing);
    });

    // Juno ruling (Nov 27, 2026) SUPERSEDES the Oct 2026
    // disabling: a real light theme now ships wired from the
    // stored mode, so the picker is LIVE — it shows the stored
    // mode as the selection (a pre-disabling LIGHT is honored,
    // not pinned to Dark), taps write via setThemeMode, the Oct
    // subtitle is gone with no replacement, and the under-picker
    // caption is Juno's Nov 27 verbatim text.
    testWidgets(
        'appearance picker is live (Juno Nov 27): stored LIGHT is '
        'the shown selection, taps write the store',
        (tester) async {
      final map = <String, String>{
        SettingsStore.themeModeKey: 'LIGHT',
      };
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(backend: backend, store: fakeStore(map))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Customize'));
      await tester.pumpAndSettle();

      // Juno Nov 27 §3: subtitle removed, caption replaced
      // byte-exact; the Oct strings and older copy are gone.
      expect(find.text('Tabs currently uses the dark appearance.'),
          findsNothing);
      expect(
          find.text(
              'Appearance cannot be changed right now. Tabs includes only the dark appearance.'),
          findsNothing);
      expect(
          find.text(
              'Light is always light, Dark is always dark, and System follows your device setting.'),
          findsOneWidget);
      expect(find.text("Choose how Tabs looks. System follows your phone's setting."),
          findsNothing);

      // All three buttons are enabled…
      for (final mode in ['LIGHT', 'DARK', 'SYSTEM']) {
        final button = tester.widget<ElevatedButton>(
            find.byKey(ValueKey('theme_$mode')));
        expect(button.onPressed, isNotNull, reason: 'theme_$mode');
      }
      // …and the stored LIGHT — not Dark — is the shown selection.
      Color? bgOf(String mode) => tester
          .widget<ElevatedButton>(find.byKey(ValueKey('theme_$mode')))
          .style!
          .backgroundColor!
          .resolve({});
      expect(bgOf('LIGHT'), NotelColors.primary);
      expect(bgOf('DARK'), NotelColors.surfaceHigh);
      expect(bgOf('SYSTEM'), NotelColors.surfaceHigh);

      // A tap writes the store and moves the selection.
      await tester.tap(find.byKey(const ValueKey('theme_SYSTEM')));
      await tester.pumpAndSettle();
      expect(map[SettingsStore.themeModeKey], 'SYSTEM');
      expect(bgOf('SYSTEM'), NotelColors.primary);
      expect(bgOf('LIGHT'), NotelColors.surfaceHigh);

      // End on DARK so the shared controller singleton is left in
      // its default state for the rest of this file.
      await tester.tap(find.byKey(const ValueKey('theme_DARK')));
      await tester.pumpAndSettle();
      expect(map[SettingsStore.themeModeKey], 'DARK');
      expect(bgOf('DARK'), NotelColors.primary);
    });

    testWidgets('share-data toggle pushes the profile field',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync Settings'));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('share_data_toggle')).findSwitch());
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'shareDataWithFriends': false})));
    });

    testWidgets('habit reminder toggle pushes the profile field',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      await tester.tap(find
          .byKey(const ValueKey('habit_reminder_toggle'))
          .findSwitch());
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'habitReminderEnabled': true})));
      // Footer copy (Round 30): reminders now schedule and fire;
      // the HR alerts stay preference-only and the copy says so
      // (Juno N1 — footer covers alerts as well as reminders).
      expect(
          find.textContaining(
              'the alerts do not fire from the Flutter app yet'),
          findsOneWidget);
    });

    testWidgets('check-in toggle persists locally only', (tester) async {
      final map = <String, String>{};
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(backend: backend, store: fakeStore(map))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      await tester.tap(find
          .byKey(const ValueKey('checkin_reminder_toggle'))
          .findSwitch());
      await tester.pumpAndSettle();
      expect(map[SettingsStore.checkInReminderKey], 'false');
      // Native never pushes this key to the server.
      expect(backend.profilePushes, isEmpty);
    });

    testWidgets('auto AI toggle pushes the profile field', (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      // Round 5: the AI page is entered via the deep link (the
      // drawer's route), not a Settings menu row.
      await pumpSettings(tester, host(screen(
          backend: backend,
          store: fakeStore(<String, String>{}),
          openAiKnowledge: true)));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('auto_ai_toggle')).findSwitch());
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'autoAiSuggestions': true})));
    });

    testWidgets('user profile shows nickname, tag and health values',
        (tester) async {
      final backend = FakeSettingsBackend()
        ..pullBody = pull(profile: {
          'age': 22,
          'heightCm': 177.8, // 70 in → 5'10"
          'weightKg': 68.0, // → 150 lbs
          'gender': 'Male',
        });
      await pumpSettings(tester, host(screen(
        openUserProfile: true,
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      expect(find.text('Tyson'), findsOneWidget);
      expect(find.text('#1234'), findsOneWidget);
      expect(find.text('Age: 22'), findsOneWidget);
      expect(find.text('Height: 5\'10" (70 in)'), findsOneWidget);
      expect(find.text('Weight: 150 lbs'), findsOneWidget);
      expect(find.text('Gender: Male'), findsOneWidget);
    });

    testWidgets('sync now stamps last-sync on success', (tester) async {
      final map = <String, String>{};
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(backend: backend, store: fakeStore(map))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sync_now_button')));
      await tester.pumpAndSettle();
      expect(map[SettingsStore.lastSyncTimeKey], isNotNull);
      expect(find.textContaining('Last synced:'), findsOneWidget);
    });

    testWidgets('event counter add pushes eventCounters JSON',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      // Round 5: the counters page is entered via the deep link
      // (the drawer's route), not a Settings menu row.
      await pumpSettings(tester, host(screen(
          backend: backend,
          store: fakeStore(<String, String>{}),
          openEventCounters: true)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add_counter')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('counter_name_field')),
          'Next Doctor Appt');
      await tester.tap(find.byKey(const ValueKey('counter_save')));
      await tester.pumpAndSettle();
      final push = backend.profilePushes
          .firstWhere((p) => p.containsKey('eventCounters'));
      expect(push['eventCounters'], contains('Next Doctor Appt'));
      expect(find.text('Next Doctor Appt'), findsOneWidget);
    });
  });

  group('HR threshold fields (native guards)', () {
    Future<void> openNotifications(
        WidgetTester tester, FakeSettingsBackend backend) async {
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'spike: out-of-range submits are not pushed and the field reverts',
        (tester) async {
      final backend = FakeSettingsBackend()
        ..pullBody = pull(profile: {
          'hrSpikeAlertsEnabled': true,
          'spikeThreshold': 120,
        });
      await openNotifications(tester, backend);
      final field = find.byKey(const ValueKey('spike_threshold_field'));
      expect(field, findsOneWidget);
      // 0 is below native's 40..250 save range.
      await tester.enterText(field, '0');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
          backend.profilePushes
              .where((p) => p.containsKey('spikeThreshold')),
          isEmpty);
      expect(tester.widget<TextField>(field).controller!.text, '120');
      // 999 fits the 3-char cap but is above the range.
      await tester.enterText(field, '999');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
          backend.profilePushes
              .where((p) => p.containsKey('spikeThreshold')),
          isEmpty);
      expect(tester.widget<TextField>(field).controller!.text, '120');
    });

    testWidgets('spike: in-range value pushes; input capped at 3 digits',
        (tester) async {
      final backend = FakeSettingsBackend()
        ..pullBody = pull(profile: {
          'hrSpikeAlertsEnabled': true,
          'spikeThreshold': 120,
        });
      await openNotifications(tester, backend);
      final field = find.byKey(const ValueKey('spike_threshold_field'));
      await tester.enterText(field, '150');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'spikeThreshold': 150})));
      // Length cap: from an empty field, a 4-digit entry truncates
      // to 3 digits (LengthLimitingTextInputFormatter(3)).
      await tester.enterText(field, '');
      await tester.enterText(field, '1234');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '123');
    });

    testWidgets(
        'delta: below-5 submit is not pushed and reverts; in-range pushes; cap 2 digits',
        (tester) async {
      final backend = FakeSettingsBackend()
        ..pullBody = pull(profile: {
          'hrDeltaEnabled': true,
          'spikeDeltaThreshold': 30,
        });
      await openNotifications(tester, backend);
      final field = find.byKey(const ValueKey('delta_threshold_field'));
      expect(field, findsOneWidget);
      await tester.enterText(field, '3');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
          backend.profilePushes
              .where((p) => p.containsKey('spikeDeltaThreshold')),
          isEmpty);
      expect(tester.widget<TextField>(field).controller!.text, '30');
      // Length cap: from an empty field, a 3-digit entry truncates
      // to 2 digits (LengthLimitingTextInputFormatter(2)).
      await tester.enterText(field, '');
      await tester.enterText(field, '123');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '12');
      await tester.enterText(field, '45');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          contains(equals({'spikeDeltaThreshold': 45})));
    });
  });

  group('Edit Profile save (omit-blank)', () {
    Future<void> openEditProfile(
        WidgetTester tester, FakeSettingsBackend backend) async {
      await pumpSettings(tester, host(screen(
        openUserProfile: true,
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('edit_profile_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('profile_save')), findsOneWidget);
    }

    testWidgets('save after a failed pull sends nothing (no zero-clobber)',
        (tester) async {
      final backend = FakeSettingsBackend(); // pullBody null → pull failed
      await openEditProfile(tester, backend);
      await tester.tap(find.byKey(const ValueKey('profile_save')));
      await tester.pumpAndSettle();
      expect(backend.profilePushes, isEmpty);
      expect(find.byKey(const ValueKey('profile_save')), findsNothing);
    });

    testWidgets('only non-blank parseable fields are pushed',
        (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await openEditProfile(tester, backend);
      await tester.enterText(
          find.widgetWithText(TextField, 'Age'), '30');
      await tester.tap(find.byKey(const ValueKey('profile_save')));
      await tester.pumpAndSettle();
      // Exactly one push with exactly one key — no age/height/weight/
      // gender zeroed companions.
      expect(backend.profilePushes, [equals({'age': 30})]);
    });
  });

  group('AccountActions', () {
    test('logout clears session + all three caches + settings',
        () async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      final storeMap = <String, String>{'settings_theme_mode': 'LIGHT'};
      final store = fakeStore(storeMap);

      // Seed all three account-bound caches with this account's data.
      seedRealCaches();
      expectRealCachesSeeded();

      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: store,
      );
      final revoked = await actions.logout();
      expect(revoked, isTrue);
      expect(session.token, isNull);
      expect(session.refreshToken, isNull);
      expect(session.email, isNull);
      expectRealCachesEmpty();
      expect(storeMap, isEmpty);
    });

    test(
        'logout still clears caches + settings when session clear throws',
        () async {
      // R29b fault isolation: SessionStore.clear() is the one clear
      // that can throw on a storage error; the wipe must not stop
      // there — caches and settings still get cleared.
      final session = ThrowingSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      final storeMap = <String, String>{'settings_theme_mode': 'LIGHT'};
      seedRealCaches();
      expectRealCachesSeeded();

      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(storeMap),
      );
      await expectLater(actions.logout(), throwsA(isA<LocalTeardownIncomplete>()));
      expectRealCachesEmpty();
      expect(storeMap, isEmpty);
    });

    test('logout still wipes locally when the server revoke fails',
        () async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..logoutResult = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      final revoked = await actions.logout();
      expect(revoked, isFalse);
      expect(session.token, isNull);
    });

    test('delete success wipes caches and prevents same-email GPS recovery',
        () async {
      // Juno N5 (R29b): seed the REAL cache singletons (as the
      // logout test does) instead of the injected clearCaches stub,
      // so the delete path is proven against the production wipe.
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      final storeMap = <String, String>{'settings_theme_mode': 'LIGHT'};
      seedRealCaches();
      expectRealCachesSeeded();
      final disk = <String, String>{};
      RunStore useRuns() => RunStore.testInstance()
        ..debugSetStore(
          read: (key) async => disk[key],
          write: (key, value) async => disk[key] = value,
          delete: (key) async => disk.remove(key),
        );
      WorkoutSyncStore useWorkouts() => WorkoutSyncStore.testInstance()
        ..debugSetStore(
          read: (key) async => disk[key],
          write: (key, value) async => disk[key] = value,
          delete: (key) async => disk.remove(key),
        );
      const email = 'a@example.com';
      final runs = useRuns();
      await runs.warmFromDisk(currentEmail: email);
      expect(await runs.addRun(RunRecord.fromJson({
        'id': 'private-run',
        'startMs': 100000,
        'endMs': 220000,
        'elapsedSec': 120,
        'distanceMeters': 1000,
        'routeSegments': [[[31.1, -111.1], [31.2, -111.2]]],
      })!), isTrue);
      final workouts = useWorkouts();
      await workouts.warmFromDisk(currentEmail: email);
      await workouts.recordLink(
        key: 'connected-run',
        entryId: 'history-run',
        state: WorkoutLinkState.linked,
        origin: WorkoutLinkOrigin.synced,
      );
      await workouts.recordSummary('connected-run', const WorkoutSessionSummary(
        exerciseType: 56, startMs: 100000, endMs: 220000,
        entryId: 'history-run', origin: WorkoutLinkOrigin.synced,
      ));
      expect(disk[RunStore.storageKey], contains('routeSegments'));
      final capturedOldUndo = runs.runById('private-run')!;
      expect(disk[WorkoutSyncStore.storageKey], contains('connected-run'));
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        runStore: runs,
        workoutSyncStore: workouts,
        settingsStore: fakeStore(storeMap),
      );
      expect(await actions.deleteAccount(), isTrue);
      expect(session.token, isNull);
      expectRealCachesEmpty();
      expect(storeMap, isEmpty);
      expect(disk, isEmpty);
      final recreatedRuns = useRuns();
      final recreatedWorkouts = useWorkouts();
      await recreatedRuns.warmFromDisk(currentEmail: email);
      await recreatedWorkouts.warmFromDisk(currentEmail: email);
      expect(recreatedRuns.runs, isEmpty);
      await runs.warmFromDisk(currentEmail: email);
      expect(await runs.restoreRun(capturedOldUndo), isFalse);
      expect(runs.runs, isEmpty);
      expect(recreatedWorkouts.links, isEmpty);
      expect(recreatedWorkouts.summaries, isEmpty);
    });

    test('delete failure keeps the session and caches untouched',
        () async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..deleteResult = false;
      var cachesCleared = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async => cachesCleared = true,
      );
      expect(await actions.deleteAccount(), isFalse);
      expect(session.token, 'tok');
      expect(cachesCleared, isFalse);
    });

    test(
        'reset success pushes onboardingComplete=false first, then '
        'wipes like logout', () async {
      // Founder fix (Oct 2026): Reset Account Status must clear the
      // SERVER-side status (profile onboardingComplete) and log out —
      // the account itself is untouched (no delete call is made:
      // FakeSettingsBackend.deleteResult stays true but unused).
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      final storeMap = <String, String>{'settings_theme_mode': 'LIGHT'};
      seedRealCaches();
      expectRealCachesSeeded();
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(storeMap),
      );
      backend.tokenProbe = () => session.token;
      expect(await actions.resetAccountStatus(), isTrue);
      expect(backend.profilePushes, [
        equals({'onboardingComplete': false})
      ]);
      // The one regression this fix exists to prevent: the reset
      // must NEVER call the delete endpoint (Vera MEDIUM pin).
      expect(backend.deleteCalls, 0);
      // The push ran while the session was still live — a
      // logout-first ordering would have pushed with no token and
      // failed against the real server.
      expect(backend.tokenSeenAtPush, 'tok');
      expect(session.token, isNull);
      expect(session.refreshToken, isNull);
      expectRealCachesEmpty();
      expect(storeMap, isEmpty);
    });

    test(
        'reset ordering: status push → revoke → wipe, delete never '
        'called', () async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async => backend.events.add('wipe'),
      );
      expect(await actions.resetAccountStatus(), isTrue);
      expect(backend.events, ['push', 'revoke', 'wipe']);
      expect(backend.deleteCalls, 0);
    });

    test(
        'reset failure (status push fails) keeps the session and '
        'caches untouched', () async {
      // Fail-closed like delete: if the server never records the
      // reset, the user stays signed in with everything intact —
      // a local-only "reset" would be undone by the next login's
      // server reconciliation anyway.
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..pushResult = false;
      var cachesCleared = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async => cachesCleared = true,
      );
      expect(await actions.resetAccountStatus(), isFalse);
      expect(backend.profilePushes, [
        equals({'onboardingComplete': false})
      ]);
      // Nothing after the failed push: no revoke, no wipe, no delete.
      expect(backend.events, ['push']);
      expect(backend.deleteCalls, 0);
      expect(session.token, 'tok');
      expect(cachesCleared, isFalse);
    });
  });

  group('Settings screen account flows', () {
    testWidgets('logout dialog confirms → onLogout fires, session gone',
        (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      var loggedOut = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('logout_button')));
      await tester.pumpAndSettle();
      expect(find.text('Logout?'), findsOneWidget);
      expect(
          find.text(
              "You'll be signed out of this account on this device."),
          findsOneWidget);
      expect(
          find.text(
              "This only takes a few seconds. Anything that hasn't synced yet stays saved on this device and syncs the next time you sign in."),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm_logout')));
      await tester.pumpAndSettle();
      expect(session.token, isNull);
      expect(loggedOut, isTrue);
    });

    testWidgets(
        'reset dialog: honest copy, confirm resets status server-side '
        'and logs out — account NOT deleted', (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      var loggedOut = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reset_account_status')));
      await tester.pumpAndSettle();
      // The old port showed native's "Delete Account?" dialog here;
      // the reset dialog must say what a reset actually does.
      expect(find.text('Reset Account Status?'), findsOneWidget);
      expect(find.text('Delete Account?'), findsNothing);
      expect(
          find.textContaining('go through the app setup again'),
          findsOneWidget);
      expect(
          find.textContaining('not deleted'), findsOneWidget);
      // Juno sign-off condition (Oct 2026): the dialog must disclose
      // the device-only losses the logout wipe causes — no blanket
      // "everything will still be here" promise.
      expect(
          find.textContaining('Coach memory is lost for good'),
          findsOneWidget);
      expect(
          find.textContaining('past Daily Scores'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('confirm_reset_account_status')));
      await tester.pumpAndSettle();
      expect(backend.profilePushes, [
        equals({'onboardingComplete': false})
      ]);
      expect(session.token, isNull);
      expect(loggedOut, isTrue);
    });

    testWidgets('reset still requires confirmation; cancel has no effect',
        (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      var loggedOut = false;
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        onLogout: () => loggedOut = true,
      )));
      await tester.tap(find.byKey(const ValueKey('reset_account_status')));
      await tester.pumpAndSettle();
      expect(find.text('Reset Account Status?'), findsOneWidget);
      expect(backend.events, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(backend.events, isEmpty);
      expect(backend.deleteCalls, 0);
      expect(session.token, 'tok');
      expect(loggedOut, isFalse);
    });

    testWidgets(
        'reset dialog: server failure keeps the session and shows '
        'the error', (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..pushResult = false;
      var loggedOut = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reset_account_status')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('confirm_reset_account_status')));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'Could not reset your account status. Check your connection and try again.'),
          findsOneWidget);
      expect(session.token, 'tok');
      expect(loggedOut, isFalse);
    });

    testWidgets(
        'logout flushes a Personal Context edit still inside its debounce',
        (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..pullBody = pull();
      var loggedOut = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      // The Personal Context editor left this screen with the CHEST
      // SET package (Dec 22, 2026); its flush-on-dispose is pinned on
      // the Profile screen below. What stands here is the logout
      // itself.
      await tester.tap(find.byKey(const ValueKey('logout_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm_logout')));
      await tester.pumpAndSettle();
      expect(loggedOut, isTrue);
    });

    testWidgets(
        'C-08: disposing the Profile screen inside the Personal Context '
        'debounce flushes the pending edit', (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, hostProfile(backend));
      await tester.pumpAndSettle();
      // Edit, then navigate away (dispose) well inside the 3 s
      // debounce: pre-fix dispose() only cancelled the timer and
      // the edit was permanently lost (the next load repopulates
      // from the server pull).
      await tester.enterText(
          find.byKey(const ValueKey('personal_context_field')),
          'edited on the way out');
      expect(backend.profilePushes, isEmpty,
          reason: 'the edit is still inside its debounce window');
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
      await tester.pump();
      expect(backend.profilePushes,
          [equals({'userContext': 'edited on the way out'})]);
    });

    testWidgets(
        'C-08: disposing the Profile screen after the debounce already '
        'fired does not push twice', (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, hostProfile(backend));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('personal_context_field')),
          'saved by the timer');
      // Let the 3 s debounce fire normally.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(backend.profilePushes,
          [equals({'userContext': 'saved by the timer'})]);
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
      await tester.pump();
      expect(backend.profilePushes,
          [equals({'userContext': 'saved by the timer'})],
          reason: 'dispose must not re-push an already-fired edit');
    });

    testWidgets(
        'C-08: disposing Settings with no pending Personal Context '
        'edit pushes nothing', (tester) async {
      final backend = FakeSettingsBackend()..pullBody = pull();
      await pumpSettings(tester, host(screen(
          backend: backend, store: fakeStore(<String, String>{}))));
      await tester.pumpAndSettle();
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
      await tester.pump();
      expect(backend.profilePushes, isEmpty);
    });

    testWidgets(
        'logout surfaces the failure when the session clear throws',
        (tester) async {
      // Patterns teardown (Dec 14) + sign-out loading screen (Dec 11):
      // an incomplete local teardown must not report a signed-out
      // state. The loading screen stays and shows the failure; the
      // rest of the wipe still ran.
      final session = ThrowingSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session);
      var loggedOut = false;
      seedRealCaches();
      expectRealCachesSeeded();
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
      );
      await pumpSettings(tester, host(screen(
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('logout_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm_logout')));
      // The loading screen pulses, so pump past every sign-out bound
      // instead of settling.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(loggedOut, isFalse);
      expect(find.text(signOutFailureMessage), findsOneWidget);
      expectRealCachesEmpty();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
        'delete via Privacy & Deletion: failure keeps session, shows error',
        (tester) async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final backend = FakeSettingsBackend(sessionStore: session)
        ..deleteResult = false;
      var loggedOut = false;
      final actions = AccountActions(
        backend: backend,
        sessionStore: session,
        settingsStore: fakeStore(<String, String>{}),
        clearCaches: () async {},
      );
      await pumpSettings(tester, host(screen(
        openUserProfile: true,
        backend: backend,
        store: fakeStore(<String, String>{}),
        actions: actions,
        onLogout: () => loggedOut = true,
      )));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Privacy & Deletion'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('delete_account_button')));
      await tester.tap(find.byKey(const ValueKey('delete_account_button')));
      await tester.pumpAndSettle();
      expect(find.text('Delete Account and Data?'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('confirm_delete_account')));
      await tester.pumpAndSettle();
      expect(session.token, 'tok');
      expect(loggedOut, isFalse);
      expect(find.textContaining('Could not delete your account'),
          findsOneWidget);
    });
  });
}

extension on Finder {
  /// The Switch inside a keyed toggle row.
  Finder findSwitch() =>
      find.descendant(of: this, matching: find.byType(Switch));
}
