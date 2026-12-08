import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'sleep_need_v2_frozen_pull.dart';
import 'test_helpers.dart';

/// Score-prior reconciliation (Dec 7, 2026; Sleep Need v2 Vera F2
/// follow-up). The Daily Score path and the Sleep screen must
/// replay Sleep Need v2 on the SAME age prior: the profile age's
/// band prior when a profile has landed, the unknown-age prior
/// (480) only when the age is genuinely unknown.
///
/// Fixture: the frozen 118-night production pull the v2 package
/// pinned (sleep_need_v2_frozen_pull.dart), loaded as store rows.

/// The frozen pull as the store's date → row map (TST, HRV, RHR —
/// the fields the store carries; the alt-TST column is a second
/// source the store does not hold).
Map<String, DailyBiometrics> _frozenStore() {
  final days = <String, DailyBiometrics>{};
  for (final line in sleepNeedV2FrozenPullCsv.trim().split('\n')) {
    final f = line.split(',');
    days[f[0]] = DailyBiometrics(
      date: f[0],
      sleepMinutes: int.parse(f[1]),
      hrvRmssdMs: f[3].isEmpty ? null : double.parse(f[3]),
      restingHrBpm: f[4].isEmpty ? null : int.parse(f[4]),
    );
  }
  return days;
}

/// The Sleep screen's replay input on its store-only paint
/// (sleep_screen.dart `_paintFromStore` → `_applySleepNeedV2`):
/// merged minutes = the store's positive minutes, so no night
/// carries a displaced second source.
List<SleepNeedV2Night> _screenNights(Map<String, DailyBiometrics> stored) {
  final merged = <String, int>{
    for (final e in stored.entries)
      if (e.value.sleepMinutes != null && e.value.sleepMinutes! > 0)
        e.key: e.value.sleepMinutes!,
  };
  final dates = <String>{...stored.keys, ...merged.keys}.toList()..sort();
  return [
    for (final d in dates)
      if (merged[d] != null)
        SleepNeedV2Night(
          date: d,
          tstMinutes: merged[d]!,
          hrvMs: stored[d]?.hrvRmssdMs ?? stored[d]?.hrvSdnnMs,
          restingHrBpm: stored[d]?.restingHrBpm,
          caloriesKcal: stored[d]?.caloriesKcal,
        ),
  ];
}

/// A real [TabsBackend] whose sync pull returns [profile].
TabsBackend _backendWithProfile(Map<String, dynamic> profile) {
  final client = MockClient((http.Request req) async {
    return http.Response(
      jsonEncode({'profile': profile}),
      200,
      headers: {'content-type': 'application/json'},
    );
  });
  return TabsBackend(
    client: client,
    sessionStore: FakeSessionStore()..token = 'fake',
  );
}

const _probeNights = [
  '2026-08-22', // first displayed baseline
  '2026-09-01',
  '2026-10-01',
  '2026-11-01',
  '2026-12-05',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TabsBackend.debugResetSharedCaches();
    clearSleepPriorProfileAge();
  });
  tearDown(clearSleepPriorProfileAge);

  test('PIN: known profile age (22) — score-path baseline EQUALS the '
      'Sleep screen baseline for the same night', () async {
    final days = _frozenStore();
    expect(days.length, 118);

    // The profile lands through the production choke point.
    final profile = await _backendWithProfile({'age': 22}).fetchProfile();
    expect(profile, isNotNull);

    // Screen path: the screen's own age parse + mapping.
    final screenPrior = sleepPriorMinutesForAge(
      sleepPriorAgeFromProfile(profile),
    );
    expect(screenPrior, 495, reason: '18–25 band');
    final screen = replaySleepNeedV2(
      _screenNights(days),
      priorMinutes: screenPrior,
    );
    SleepNeedV2NightResult screenRow(String d) =>
        screen.nights.firstWhere((r) => r.date == d);

    // The 480 replay, to prove the pin discriminates: on this
    // fixture the two priors give different displayed baselines.
    final at480 = replaySleepNeedV2(_screenNights(days), priorMinutes: 480);
    var differsFrom480 = 0;

    for (final d in _probeNights) {
      // Score path exactly as every production caller invokes it:
      // no prior argument.
      final c = computeDailyScore(days, d)!;
      expect(
        c.sleepBaselineMinutes,
        screenRow(d).baselineMinutes!.round(),
        reason: '$d baseline: score path vs screen',
      );
      expect(
        c.sleepNeedMinutes,
        screenRow(d).tonightNeedMinutes!.round(),
        reason: '$d TonightNeed: score path vs screen',
      );
      final b480 = at480.nights
          .firstWhere((r) => r.date == d)
          .baselineMinutes!
          .round();
      if (b480 != c.sleepBaselineMinutes) differsFrom480++;
    }
    expect(
      differsFrom480,
      greaterThan(0),
      reason:
          'fixture must separate 495 from 480, or the pin '
          'proves nothing',
    );
  });

  test('FALLBACK PIN: no profile age — the score path is exactly the '
      '480-prior result (pre-change behavior)', () {
    final days = _frozenStore();
    final at480 = replaySleepNeedV2(_screenNights(days), priorMinutes: 480);
    for (final d in _probeNights) {
      final c = computeDailyScore(days, d)!;
      final explicit480 = computeDailyScore(
        days,
        d,
        priorMinutes: sleepNeedPriorUnknownAge,
      )!;
      expect(c.sleepBaselineMinutes, explicit480.sleepBaselineMinutes);
      expect(c.sleepNeedMinutes, explicit480.sleepNeedMinutes);
      expect(c.sleepScore, explicit480.sleepScore);
      expect(
        c.sleepBaselineMinutes,
        at480.nights.firstWhere((r) => r.date == d).baselineMinutes!.round(),
      );
    }
  });

  test('a profile with no usable age falls back to 480; a failed pull '
      'leaves the recorded age alone', () {
    recordSleepPriorProfile({'age': 22});
    expect(currentSleepPriorMinutes(), 495);
    recordSleepPriorProfile(null); // failed pull: not evidence
    expect(currentSleepPriorMinutes(), 495);
    recordSleepPriorProfile({'age': 0});
    expect(currentSleepPriorMinutes(), 480);
    recordSleepPriorProfile({'age': 70});
    expect(currentSleepPriorMinutes(), 450);
    recordSleepPriorProfile(<String, dynamic>{});
    expect(currentSleepPriorMinutes(), 480);
  });

  test('sign-out (SessionStore.clear) forgets the age — no prior '
      'carries across accounts', () async {
    recordSleepPriorProfile({'age': 22});
    expect(currentSleepPriorMinutes(), 495);
    // Real SessionStore: its secure-storage deletes fail soft in
    // the test binding; the prior clear runs first regardless.
    await SessionStore().clear();
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);
  });

  test('every served sync pull records the age — direct body readers '
      'too, not only fetchProfile', () async {
    final body = await _backendWithProfile({'age': 22}).fetchSyncPull();
    expect(body, isNotNull);
    expect(currentSleepPriorMinutes(), 495);
  });

  test('a pull in flight across sign-out does not record the previous '
      "account's age", () async {
    final gate = Completer<void>();
    final session = FakeSessionStore()..token = 'account-a';
    final backend = TabsBackend(
      client: MockClient((http.Request req) async {
        await gate.future;
        return http.Response(
          jsonEncode({
            'profile': {'age': 22},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
      sessionStore: session,
    );
    final pending = backend.fetchProfile();
    await Future<void>.delayed(Duration.zero);
    // Sign-out lands while the pull is in flight.
    session.token = null;
    clearSleepPriorProfileAge();
    gate.complete();
    await pending;
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);
  });

  test('sign-out that clears the age before its token delete lands '
      'still voids an in-flight record', () async {
    final gate = Completer<void>();
    final session = FakeSessionStore()..token = 'account-a';
    final backend = TabsBackend(
      client: MockClient((http.Request req) async {
        await gate.future;
        return http.Response(
          jsonEncode({
            'profile': {'age': 22},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
      sessionStore: session,
    );
    final pending = backend.fetchProfile();
    await Future<void>.delayed(Duration.zero);
    // SessionStore.clear forgets the age FIRST; the token is still
    // readable (its secure-storage delete has not landed yet).
    clearSleepPriorProfileAge();
    gate.complete();
    await pending;
    expect(session.token, 'account-a');
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);
  });

  test('ship marker string', () {
    expect(sleepPriorUnifiedMarker, 'sleep_prior_unified_v1');
  });
}
