// Hygiene release parity (Dec 11, 2026; Claude lane, main-hygiene
// package Item 2): main.dart behavior carried by release/vc100116
// that main lacked, ported release -> main.
//
// Ported here: register-path WorkoutSyncStore + RunStore owner
// claims (release fe990a45, merged as 2d66e4a7). The tests below are
// the release-side test/register_owner_claims_test.dart, unchanged
// in substance (its seams are byte-identical on main). They fail on
// main without the two `_onRegisterSuccess` claims and pass with them.
//
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

import 'email_verification_flow_test.dart' as evf;
import 'test_helpers.dart';

/// Register-path wipe coverage (Claude lane, Dec 7, 2026; follow-up
/// "r70 register-path coverage" from the A2 test-health package).
///
/// A fresh email/password registration on a device that still holds
/// a PREVIOUS account's retained local stores must claim every
/// owner-bound store for the new account, exactly as login does.
///
/// Conviction this file pins: `_onRegisterSuccess` (lib/main.dart)
/// claimed every owner-bound store login claims EXCEPT RunStore and
/// WorkoutSyncStore. Neither store re-checks its owner on write, so
/// after "A logs out → B registers" (no restart):
///  - A's local-only runs and workout links stayed live in B's
///    session (A's runs render for B; A's tombstones suppress B's
///    workout sync);
///  - B's first imported run persisted under A's ownerEmail;
///  - B's next cold start (warmFromDisk as B) saw a foreign blob and
///    deleted it — B's runs, local-only, gone for good. If A signed
///    back in before that restart instead, A's store carried B's run.
/// The fix adds the two missing claims; these tests fail without it.

const _previous = 'previous@tabs.app';
// The address evf.driveRegister types and the register body echoes.
const _registered = 'pending@tabs.app';

class _Disk {
  final map = <String, String>{};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

RunRecord _run(String id, {required String fileSha, required int startMs}) =>
    RunRecord(
      id: id,
      sourceFormat: 'gpx',
      sourceFileName: 'run.gpx',
      fileSha256: fileSha,
      fingerprint: 'fp-$id',
      title: null,
      sportLabel: 'Running',
      startMs: startMs,
      endMs: startMs + 1800000,
      elapsedSec: 1800,
      movingSec: 1700,
      distanceMeters: 5000,
      paceSecPerMile: 547,
      avgHrBpm: 150,
      maxHrBpm: 175,
      calories: null,
      elevationGainM: 40,
      hrSeries: [
        HrSample(timeMs: startMs, bpm: 140),
        HrSample(timeMs: startMs + 60000, bpm: 150),
      ],
      entryId: null,
      entryLinkState: null,
      importedAtMs: startMs + 3600000,
    );

AuthApiClient _registerApi() => AuthApiClient(
  client: MockClient((request) async {
    if (request.url.path == '/api/auth/register') {
      return http.Response(
        jsonEncode({
          'token': 'tok',
          'refreshToken': 'ref',
          'email': _registered,
          'userId': 'new-account-id',
        }),
        200,
      );
    }
    return http.Response('nf', 404);
  }),
);

String? _ownerOnDisk(_Disk disk, String key) {
  final raw = disk.map[key];
  if (raw == null) return null;
  return (jsonDecode(raw) as Map<String, dynamic>)['ownerEmail'] as String?;
}

/// Body of `void <name>(...) { ... }` in lib/main.dart, by brace
/// matching from the signature. Fails loudly if the method moved.
String _methodBody(String src, String signature) {
  final start = src.indexOf(signature);
  expect(start, isNonNegative, reason: '$signature not found in main.dart');
  final open = src.indexOf('{', start);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      depth--;
      if (depth == 0) return src.substring(open, i + 1);
    }
  }
  fail('unbalanced braces after $signature');
}

/// Receivers of every owner-mismatch claim in [body]: `X.instance`,
/// `X()` and field receivers (`_onboardingStore`), for both
/// `clearIfOwnerMismatch` and `clearIdentityIfOwnerMismatch`. Line
/// comments are stripped first so a commented-out claim never counts.
Set<String> _ownerClaims(String body) {
  final code = body.replaceAll(RegExp(r'//[^\n]*'), '');
  return RegExp(
    r'([A-Za-z_][A-Za-z0-9_]*(?:\.instance|\(\))?)\s*'
    r'\.\s*clear(?:Identity)?IfOwnerMismatch\(',
  ).allMatches(code).map((m) => m.group(1)!).toSet();
}

void main() {
  late _Disk runDisk;
  late _Disk workoutDisk;

  setUp(() async {
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
    runDisk = _Disk();
    workoutDisk = _Disk();
    RunStore.instance
      ..debugReset()
      ..debugSetStore(
        read: runDisk.read,
        write: runDisk.write,
        delete: runDisk.delete,
      );
    WorkoutSyncStore.instance
      ..debugReset()
      ..debugSetStore(
        read: workoutDisk.read,
        write: workoutDisk.write,
        delete: workoutDisk.delete,
      );

    // Account A's session: a local-only run and a workout tombstone,
    // retained across A's logout by design ("retained for the SAME
    // account across logout, dropped for a different account").
    await RunStore.instance.warmFromDisk(currentEmail: _previous);
    expect(
      await RunStore.instance.addRun(
        _run('a-run', fileSha: 'sha-a', startMs: 1000000),
      ),
      isTrue,
    );
    await WorkoutSyncStore.instance.warmFromDisk(currentEmail: _previous);
    await WorkoutSyncStore.instance.recordLink(
      key: 'hc-session-a',
      entryId: 'entry-a',
      state: WorkoutLinkState.linked,
      origin: WorkoutLinkOrigin.synced,
    );
    expect(_ownerOnDisk(runDisk, RunStore.storageKey), _previous);
    expect(_ownerOnDisk(workoutDisk, WorkoutSyncStore.storageKey), _previous);
  });

  tearDown(() => TabsBackend.onSessionExpired = null);

  testWidgets('fresh registration claims RunStore and WorkoutSyncStore for the '
      'new account (previous account data never live in its session)', (
    tester,
  ) async {
    await evf.pumpFlow(
      tester,
      session: FakeSessionStore(),
      authApi: _registerApi(),
    );
    await evf.driveRegister(tester);
    await tester.pump();

    expect(
      find.text('Privacy & Data Consent'),
      findsOneWidget,
      reason: 'plain register must reach onboarding at consent',
    );

    expect(RunStore.instance.ownerEmail, _registered);
    expect(
      RunStore.instance.runs,
      isEmpty,
      reason:
          "the previous account's runs must not be live for the "
          'freshly registered account',
    );
    expect(runDisk.map.containsKey(RunStore.storageKey), isFalse);

    expect(WorkoutSyncStore.instance.ownerEmail, _registered);
    expect(
      WorkoutSyncStore.instance.links,
      isEmpty,
      reason:
          "the previous account's links/tombstones must not "
          "suppress the new account's workout sync",
    );
    expect(workoutDisk.map.containsKey(WorkoutSyncStore.storageKey), isFalse);
  });

  testWidgets("the new account's first run is stored under ITS owner and "
      'survives the next cold start (the convicted loss path)', (tester) async {
    await evf.pumpFlow(
      tester,
      session: FakeSessionStore(),
      authApi: _registerApi(),
    );
    await evf.driveRegister(tester);
    await tester.pump();

    final b = _run('b-run', fileSha: 'sha-b', startMs: 5000000);
    expect(await RunStore.instance.addRun(b), isTrue);
    expect(
      _ownerOnDisk(runDisk, RunStore.storageKey),
      _registered,
      reason:
          "the new account's run must never be stamped with the "
          "previous account's owner",
    );

    // Next cold start of the new account's session: a fresh store
    // over the same disk warms for the registered email.
    final coldStart = RunStore.testInstance()
      ..debugSetStore(
        read: runDisk.read,
        write: runDisk.write,
        delete: runDisk.delete,
      );
    await coldStart.warmFromDisk(currentEmail: _registered);
    expect(coldStart.runs.map((r) => r.id), [
      'b-run',
    ], reason: "the new account's run must survive its own restart");
  });

  test('register claims every owner-bound store login claims (parity pin)', () {
    final src = File('lib/main.dart').readAsStringSync();
    final login = _ownerClaims(_methodBody(src, 'void _onLoginSuccess('));
    final register = _ownerClaims(_methodBody(src, 'void _onRegisterSuccess('));
    expect(
      login,
      containsAll(<String>[
        'RunStore.instance',
        'WorkoutSyncStore.instance',
        'SettingsStore()',
        '_onboardingStore',
      ]),
      reason: 'sanity: the scan must see the login claims',
    );
    expect(
      login.difference(register),
      isEmpty,
      reason:
          'every owner-bound store login claims must also be '
          'claimed by a fresh registration',
    );
  });
}
