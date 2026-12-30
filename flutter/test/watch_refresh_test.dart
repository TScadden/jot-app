import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';

// Watch-initiated refresh ("the watch asks the phone", DESIGN.md
// §2, Dec 11, 2026; amendment Dec 11, 11:47 PM CST — the post is
// a named step of the run). Fail-first: written and run RED
// before answerWatchRefresh existed.
//
// The ask run, in order: validate the ask → owner/session gate →
// freshness-floor decision (last capture stamp AND its recorded
// post outcome) → full run (capture seam, then the NAMED post
// step) / answer-only / post-repair → pushToday → ack on
// /tabs/refresh-ack → the `watchRefresh` diagnostics record.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.notel.notel.playground.flutter/wear');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime(2026, 12, 7, 14, 0);
  const today = '2026-12-07';
  const email = 'watch-refresh@example.com';
  const node = 'phone-node-asker';

  Map<String, dynamic> askFor({
    String version = '1',
    String date = today,
    String sourceNodeId = node,
  }) =>
      {'version': version, 'date': date, 'sourceNodeId': sourceNodeId};

  group('freshness floor (pure decision)', () {
    final nowMs = now.millisecondsSinceEpoch;
    int ago(Duration d) => nowMs - d.inMilliseconds;
    HealthCaptureCompletion completion(
      int atMs, {
      String date = today,
      String? postCode,
    }) =>
        (completedAtMs: atMs, date: date, postCode: postCode, rowsDigest: null);

    test('inside the floor with the post recorded sent → answer-only', () {
      expect(
        decideWatchRefreshPath(
          completion: completion(
            ago(const Duration(minutes: 2)),
            postCode: watchRefreshPostSent,
          ),
          now: now,
        ),
        WatchRefreshPath.answerOnly,
      );
    });

    test('past the floor → full run', () {
      expect(
        decideWatchRefreshPath(
          completion: completion(
            ago(const Duration(minutes: 5)),
            postCode: watchRefreshPostSent,
          ),
          now: now,
        ),
        WatchRefreshPath.full,
      );
      expect(
        decideWatchRefreshPath(completion: null, now: now),
        WatchRefreshPath.full,
      );
    });

    test('a capture stamped on a previous day never satisfies the floor', () {
      final midnight = DateTime(2026, 12, 7, 0, 1);
      expect(
        decideWatchRefreshPath(
          completion: completion(
            DateTime(2026, 12, 6, 23, 59).millisecondsSinceEpoch,
            date: '2026-12-06',
            postCode: watchRefreshPostSent,
          ),
          now: midnight,
        ),
        WatchRefreshPath.full,
      );
    });

    test('a future-stamped capture (clock skew) never satisfies the floor', () {
      expect(
        decideWatchRefreshPath(
          completion: completion(nowMs + 60000, postCode: watchRefreshPostSent),
          now: now,
        ),
        WatchRefreshPath.full,
      );
    });

    test('inside the floor with the POST missing or failed takes repair', () {
      final capture = ago(const Duration(minutes: 2));
      for (final post in [null, watchRefreshPostFailed]) {
        expect(
          decideWatchRefreshPath(
            completion: completion(capture, postCode: post),
            now: now,
          ),
          WatchRefreshPath.postRepair,
          reason: 'post=$post',
        );
      }
    });
  });

  group('answerWatchRefresh', () {
    late Map<String, String> historyValues;
    late HealthHistoryStore history;
    late List<Map<String, dynamic>> pushes;
    late List<Map<String, dynamic>> acks;
    late int captureCalls;
    late int postCalls;

    HealthHistoryStore historyWith() => HealthHistoryStore.testInstance()
      ..debugSetStore(
        read: (k) async => historyValues[k],
        write: (k, v) async => historyValues[k] = v,
        delete: (k) async => historyValues.remove(k),
      );

    WearCompanionSync sync({
      SessionStore? session,
      DateTime Function()? clock,
      HealthHistoryStore? store,
    }) {
      final detail = HeartDayDetailStore.testInstance()
        ..debugSetIO(
          readDay: (_) async => null,
          writeDay: (_, _) async {},
          deleteDay: (_) async {},
          readIndex: () async => null,
          writeIndex: (_) async {},
        );
      final series = HeartDaySeriesStore.testInstance()
        ..debugSetIO(
          readDay: (_) async => null,
          writeDay: (_, _) async {},
          deleteDay: (_) async {},
          readIndex: () async => null,
          writeIndex: (_) async {},
        );
      final coverageValues = <String, String>{};
      final coverage = HcCoverageStore.testInstance()
        ..debugSetStore(
          read: (k) async => coverageValues[k],
          write: (k, v) async => coverageValues[k] = v,
        );
      return WearCompanionSync(
        store ?? history,
        detail,
        session ?? SessionStore(),
        clock ?? () => now,
        coverage,
        series,
      );
    }

    Future<bool> recordFakePost(
      HealthHistoryStore store,
      int captureAtMs,
      Future<bool> Function() post,
    ) async {
      final sent = await post();
      await store.recordCapturePost(
        stamp: store.ownerStamp,
        captureAtMs: captureAtMs,
        sent: sent,
        atMs: captureAtMs,
      );
      return sent;
    }

    Future<bool> Function({HealthCaptureCompletion? repair}) postSeam({
      bool sent = true,
    }) => ({HealthCaptureCompletion? repair}) async {
          postCalls++;
          return sent;
        };

    Future<({bool ran, Future<bool>? post})> Function() captureSeam({
      bool ran = true,
      bool sent = true,
      Future<bool> Function()? post,
    }) => () async {
          captureCalls++;
          if (!ran) return (ran: false, post: null);
          final captureAtMs = now.millisecondsSinceEpoch;
          await history.markCaptured(captureAtMs, captureDate: today);
          return (
            ran: true,
            post: recordFakePost(history, captureAtMs, post ?? postSeam(sent: sent)),
          );
        };

    CaptureDiagnostic? record() =>
        history.lastCaptureDiagnostics[watchRefreshDiagnosticsKey];

    setUp(() async {
      historyValues = {};
      FlutterSecureStorage.setMockInitialValues({'user_email': email});
      history = historyWith();
      await history.warmFromDisk(currentEmail: email);
      await history.mergeRefresh([DailyBiometrics(date: today, spikeCount: 4)]);
      pushes = [];
      acks = [];
      captureCalls = 0;
      postCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'putToday') {
          pushes.add(
              jsonDecode(call.arguments as String) as Map<String, dynamic>);
          return null;
        }
        if (call.method == 'sendWatchMessage') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          acks.add({
            'nodeId': args['nodeId'],
            'path': args['path'],
            'payload': jsonDecode(args['payload'] as String),
          });
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      FlutterSecureStorage.setMockInitialValues({});
    });

    DailyScoreBackgroundRunner composedRunner({
      required DailyBiometricsSync biometrics,
      required HealthConnectService hc,
      required HealthHistoryStore store,
      required DateTime Function() clock,
      Future<void> Function()? beforeReturn,
    }) {
      final coverageValues = <String, String>{};
      final coverage = HcCoverageStore.testInstance()
        ..debugSetStore(
          read: (k) async => coverageValues[k],
          write: (k, v) async => coverageValues[k] = v,
        );
      final capture = HealthHistorySync.withDeps(
        store: store,
        hc: hc,
        now: clock,
        coverageStore: coverage,
        biometricsSync: biometrics,
      );
      return DailyScoreBackgroundRunner(
        store: store,
        hasBackgroundAccess: () async => true,
        probeChannel: () async => true,
        runCaptureWithPost: (skipCapture) async {
          final result = await DailyScoreBackgroundRunner.captureAndSendSpikeInput(
            capture,
            skipCapture: skipCapture,
          );
          await beforeReturn?.call();
          return result;
        },
        scorePastDays: (_) async => 0,
        notifier: _NoopNotifier(),
        now: clock,
        readSessionEmail: () async => email,
      );
    }

    for (final fast in [true, false]) {
      test('real capture tail, ${fast ? 'fast' : 'slow'} POST is sent once',
          () async {
        final enteredPost = Completer<void>();
        final releasePost = Completer<void>();
        final captureReturned = Completer<void>();
        final releaseRunner = Completer<void>();
        final biometrics = DailyBiometricsSync.withDeps(
          store: history,
          ownerProvider: () async => email,
          rowPoster: (_) async {
            postCalls++;
            if (!enteredPost.isCompleted) enteredPost.complete();
            await releasePost.future;
            return true;
          },
          fetcher: () async => const [],
        );
        final runner = composedRunner(
          biometrics: biometrics,
          hc: _CaptureHc(),
          store: history,
          clock: () => now,
          beforeReturn: () async {
            captureReturned.complete();
            await releaseRunner.future;
          },
        );
        final answer = sync().answerWatchRefresh(
          inputData: askFor(),
          runCapture: () async {
            final result = await runner.run();
            return (ran: result.captureRan, post: result.capturePost);
          },
          postBiometrics: biometrics.syncAfterCapture,
        );
        await enteredPost.future;
        final tailPost = biometrics.syncAfterCapture();
        await captureReturned.future;
        if (fast) {
          releasePost.complete();
          expect(await tailPost, isTrue);
        }
        releaseRunner.complete();
        if (!fast) {
          await Future<void>.delayed(Duration.zero);
          expect(acks, isEmpty, reason: 'the captured POST is still pending');
          releasePost.complete();
        }
        final result = await answer;
        expect(result.outcome, watchRefreshOutcomeFull);
        expect(result.postCode, watchRefreshPostSent);
        expect(postCalls, 1);
      });
    }

    test('real capture with an empty series makes no POST and is incomplete',
        () async {
      historyValues.clear();
      history = historyWith();
      final biometrics = DailyBiometricsSync.withDeps(
        store: history,
        ownerProvider: () async => email,
        rowPoster: (_) async {
          postCalls++;
          return true;
        },
        fetcher: () async => const [],
      );
      final runner = composedRunner(
        biometrics: biometrics,
        hc: _CaptureHc(),
        store: history,
        clock: () => now,
      );
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: () async {
          final result = await runner.run();
          return (ran: result.captureRan, post: result.capturePost);
        },
        postBiometrics: biometrics.syncAfterCapture,
      );
      expect(await history.readAll(), isEmpty);
      expect(postCalls, 0);
      expect(result.outcome, watchRefreshOutcomeIncompletePost);
      expect(result.postCode, watchRefreshPostFailed);
    });

    test('post-run session read failure preserves both settled leg codes',
        () async {
      final result = await sync(session: _FailingRecheck(email))
          .answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(pushes, isEmpty);
      expect(acks, isEmpty);
      expect(result.ranCapture, isTrue);
      expect(result.postCode, watchRefreshPostSent);
      expect(record()?.captureCode, watchRefreshCaptureRan);
      expect(record()?.postCode, watchRefreshPostSent);
    });

    test('two overlapping asks from separate warm stores run one capture',
        () async {
      final other = historyWith();
      await other.warmFromDisk(currentEmail: email);
      final firstEntered = Completer<void>();
      final finishCapture = Completer<void>();
      var clock = now;
      Future<({bool ran, Future<bool>? post})> capture(HealthHistoryStore store) async {
        captureCalls++;
        if (!firstEntered.isCompleted) firstEntered.complete();
        await finishCapture.future;
        final captureAtMs = clock.millisecondsSinceEpoch;
        await store.markCaptured(captureAtMs, captureDate: today);
        return (ran: true, post: recordFakePost(store, captureAtMs, postSeam()));
      }

      final first = sync(clock: () => clock).answerWatchRefresh(
        inputData: askFor(),
        runCapture: () => capture(history),
        postBiometrics: postSeam(),
      );
      await firstEntered.future;
      final second = sync(
        clock: () => clock,
        store: other,
      ).answerWatchRefresh(
        inputData: askFor(),
        runCapture: () => capture(other),
        postBiometrics: postSeam(),
      );
      await Future<void>.delayed(Duration.zero);
      clock = clock.add(const Duration(minutes: 6));
      finishCapture.complete();
      final results = await Future.wait([first, second]);
      expect(captureCalls, 1);
      expect(postCalls, 1);
      expect(results.map((r) => r.outcome), [
        watchRefreshOutcomeFull,
        watchRefreshOutcomeAnswerOnly,
      ]);
    });

    test(
      'a watch ask uses the periodic completion despite a held row conflict',
      () async {
        await history.mergeRefresh([
          const DailyBiometrics(date: today, restingHrBpm: 60),
        ]);
        final older = now.subtract(const Duration(minutes: 10));
        await history.markCaptured(older.millisecondsSinceEpoch);
        final waitingStore = historyWith();
        await waitingStore.warmFromDisk(currentEmail: email);
        final startedCapture = Completer<void>();
        final releaseCapture = Completer<void>();
        final startedPost = Completer<void>();
        final releasePost = Completer<void>();
        var clock = now;
        final periodic = composedRunner(
          biometrics: DailyBiometricsSync.withDeps(
            store: history,
            ownerProvider: () async => email,
            rowPoster: (_) async {
              postCalls++;
              startedPost.complete();
              await releasePost.future;
              return true;
            },
            fetcher: () async => throw StateError('GET unavailable after POST'),
          ),
          hc: _CaptureHc(
            restingHistory: const [(date: today, bpm: 65)],
            beforeRestingRead: () async {
              startedCapture.complete();
              await releaseCapture.future;
            },
          ),
          store: history,
          clock: () => clock,
        );
        final periodicRun = periodic.runPeriodic();
        await startedCapture.future;
        final useFreshCapture =
            sync(clock: () => clock, store: waitingStore).answerWatchRefresh(
          inputData: askFor(),
          runCapture: captureSeam(),
          postBiometrics: postSeam(),
        );
        clock = now.add(const Duration(minutes: 6));
        releaseCapture.complete();
        await startedPost.future;
        expect(acks, isEmpty);
        releasePost.complete();
        final capture = await periodicRun;
        expect(capture.captureRan, isTrue);
        expect(await capture.capturePost, isTrue);
        expect(history.lastCaptureMs, clock.millisecondsSinceEpoch);
        final watch = await useFreshCapture;
        expect(watch.outcome, watchRefreshOutcomeAnswerOnly);
        expect(captureCalls, 0);
        expect(postCalls, 1);
        expect((await waitingStore.readDay(today))?.restingHrBpm, 60);
        expect(waitingStore.lastCaptureMs, older.millisecondsSinceEpoch);

        final nextWaiter = historyWith();
        final nextAnswer = await sync(clock: () => clock, store: nextWaiter)
            .answerWatchRefresh(
          inputData: askFor(),
          runCapture: captureSeam(),
          postBiometrics: postSeam(),
        );
        expect(nextAnswer.outcome, watchRefreshOutcomeAnswerOnly);
        expect(captureCalls, 0);
        expect(postCalls, 1);
      },
    );

    test(
      'a periodic wake arriving during a full watch run skips its capture',
      () async {
        await history.mergeRefresh([
          const DailyBiometrics(date: today, restingHrBpm: 60),
        ]);
        final older = now.subtract(const Duration(minutes: 10));
        await history.markCaptured(older.millisecondsSinceEpoch);
        final waitingStore = historyWith();
        await waitingStore.warmFromDisk(currentEmail: email);
        final enteredCapture = Completer<void>();
        final finishCapture = Completer<void>();
        final watchCapture = captureSeam();
        final watch = sync().answerWatchRefresh(
          inputData: askFor(),
          runCapture: () async {
            enteredCapture.complete();
            await finishCapture.future;
            await history.mergeRefresh([
              const DailyBiometrics(date: today, restingHrBpm: 65),
            ]);
            return watchCapture();
          },
          postBiometrics: postSeam(),
        );
        await enteredCapture.future;
        final periodic = DailyScoreBackgroundRunner(
          store: waitingStore,
          hasBackgroundAccess: () async => true,
          probeChannel: () async => true,
          runCapture: () async {
            captureCalls++;
            return true;
          },
          now: () => now,
          scorePastDays: (_) async => 0,
          notifier: _NoopNotifier(),
          readSessionEmail: () async => email,
        ).runPeriodic();
        finishCapture.complete();
        expect((await watch).outcome, watchRefreshOutcomeFull);
        expect((await periodic).captureAttempted, isFalse);
        expect(captureCalls, 1);
        expect(postCalls, 1);
        expect((await waitingStore.readDay(today))?.restingHrBpm, 60);
        expect(waitingStore.lastCaptureMs, older.millisecondsSinceEpoch);
      },
    );

    test('a capture crossing midnight cannot certify the new day', () async {
      var clock = DateTime(2026, 12, 7, 23, 59);
      final started = Completer<void>();
      final finish = Completer<void>();
      final periodic = composedRunner(
        biometrics: DailyBiometricsSync.withDeps(
          store: history,
          ownerProvider: () async => email,
          rowPoster: (_) async => true,
          fetcher: () async => const [],
        ),
        hc: _CaptureHc(
          beforeRestingRead: () async {
            started.complete();
            await finish.future;
          },
        ),
        store: history,
        clock: () => clock,
      ).runPeriodic();
      await started.future;
      clock = DateTime(2026, 12, 8, 0, 1);
      finish.complete();
      final previousDay = await periodic;
      expect(previousDay.captureRan, isTrue);
      expect(await previousDay.capturePost, isTrue);
      expect(history.lastCaptureMs, clock.millisecondsSinceEpoch);

      final reopened = historyWith();
      final nextDay =
          await sync(clock: () => clock, store: reopened).answerWatchRefresh(
        inputData: askFor(date: '2026-12-08'),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(nextDay.outcome, watchRefreshOutcomeFull);
      expect(captureCalls, 1);
    });

    group('ask validation', () {
      for (final bad in <String, Map<String, dynamic>?>{
        'wrong date': askFor(date: '2026-12-06'),
        'wrong version': askFor(version: '2'),
        'non-numeric version': askFor(version: 'one'),
        'malformed date': askFor(date: 'yesterday'),
        'no source node': askFor(sourceNodeId: ''),
        'missing keys': {'date': today},
        'non-string values': {'version': 1, 'date': today, 'sourceNodeId': node},
        'null input data': null,
      }.entries) {
        test('${bad.key} → ignored: no run, no push, no ack, no throw',
            () async {
          final result = await sync().answerWatchRefresh(
            inputData: bad.value,
            runCapture: captureSeam(),
            postBiometrics: postSeam(),
          );
          expect(result.outcome, watchRefreshOutcomeIgnored);
          expect(captureCalls, 0);
          expect(postCalls, 0);
          expect(pushes, isEmpty);
          expect(acks, isEmpty);
          expect(record(), isNull,
              reason: 'an ignored ask leaves no run record');
        });
      }
    });

    test(
        'answer-only (inside floor, post recorded sent): capture NOT '
        'invoked, still pushes, acks ranCapture: false', () async {
      await history.markCaptured(
          now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch, captureDate: today);
      await history.recordWatchRefreshOutcome(
        outcomeCode: watchRefreshOutcomeFull,
        captureCode: watchRefreshCaptureRan,
        postCode: watchRefreshPostSent,
        captureAtMs: history.lastCaptureMs,
        atMs: now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
      );
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 0);
      expect(postCalls, 0);
      expect(pushes, hasLength(1));
      expect(pushes.single['date'], today);
      expect(acks, hasLength(1));
      expect(acks.single['nodeId'], node);
      expect(acks.single['path'], '/tabs/refresh-ack');
      expect(acks.single['payload'], {
        'v': 1,
        'date': today,
        'ranCapture': false,
        'payloadStampMs': now.millisecondsSinceEpoch,
      });
      expect(result.outcome, watchRefreshOutcomeAnswerOnly);
      expect(result.ranCapture, isFalse);
      expect(record()?.errorCode, watchRefreshOutcomeAnswerOnly);
    });

    test(
        'full run (past floor): capture once, the run issues the post '
        'itself exactly once, pushes, acks ranCapture: true, records '
        'watchRefresh', () async {
      await history.markCaptured(
          now.subtract(const Duration(minutes: 30)).millisecondsSinceEpoch, captureDate: today);
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 1);
      expect(postCalls, 1, reason: 'the post is a named step of the run');
      expect(pushes, hasLength(1));
      expect(acks.single['payload']['ranCapture'], isTrue);
      expect(acks.single['payload']['payloadStampMs'],
          pushes.single['generatedAtMs']);
      expect(result.outcome, watchRefreshOutcomeFull);
      expect(result.complete, isTrue);
      expect(result.postCode, watchRefreshPostSent);
      expect(record()?.errorCode, watchRefreshOutcomeFull);
      expect(record()?.captureCode, watchRefreshCaptureRan);
      expect(record()?.postCode, watchRefreshPostSent);
    });

    test(
        'THE POST IS A NAMED STEP: capture succeeds, post returns false → '
        'INCOMPLETE with the post outcome named, never a plain success',
        () async {
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(sent: false),
        postBiometrics: postSeam(sent: false),
      );
      expect(captureCalls, 1);
      expect(postCalls, 1);
      expect(result.complete, isFalse);
      expect(result.outcome, watchRefreshOutcomeIncompletePost);
      expect(result.postCode, watchRefreshPostFailed);
      expect(record()?.errorCode, watchRefreshOutcomeIncompletePost);
      expect(record()?.captureCode, watchRefreshCaptureRan);
      expect(record()?.postCode, watchRefreshPostFailed);
    });

    test(
        'tonight\'s shape: the next ask inside the floor after a failed '
        'post does a POST-REPAIR (post issued, capture NOT re-run), then '
        'pushes and acks', () async {
      // 11:30 PM: a capture computed fresh data, but no post went
      // out (the post seam failed).
      await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(sent: false),
        postBiometrics: postSeam(sent: false),
      );
      captureCalls = 0;
      postCalls = 0;
      pushes.clear();
      acks.clear();
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 0, reason: 'inside the floor: no capture re-run');
      expect(postCalls, 1, reason: 'the unsent post is repaired');
      expect(pushes, hasLength(1));
      expect(acks.single['payload']['ranCapture'], isFalse);
      expect(result.outcome, watchRefreshOutcomePostRepair);
      expect(result.complete, isTrue);
      expect(record()?.errorCode, watchRefreshOutcomePostRepair);
      expect(record()?.postCode, watchRefreshPostSent);
    });

    test(
        'a capture that ran outside the ask (no recorded post) inside the '
        'floor is post-repaired, not answered blind', () async {
      await history.markCaptured(
          now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch, captureDate: today);
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 0);
      expect(postCalls, 1);
      expect(result.outcome, watchRefreshOutcomePostRepair);
    });

    test('a failed post-repair reports incomplete with the post named',
        () async {
      await history.markCaptured(
          now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch, captureDate: today);
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(sent: false),
      );
      expect(result.complete, isFalse);
      expect(result.outcome, watchRefreshOutcomeIncompleteRepair);
      expect(record()?.postCode, watchRefreshPostFailed);
    });

    test(
      'POST repair cannot certify a newer capture after sending older rows',
      () async {
        final foreground = history;
        await foreground.mergeRefresh([
          const DailyBiometrics(date: today, restingHrBpm: 60),
        ]);
        final captureStore = historyWith();
        await captureStore.warmFromDisk(currentEmail: email);
        await captureStore.mergeRefresh([
          const DailyBiometrics(date: today, restingHrBpm: 65),
        ]);
        final capturedAt = now.millisecondsSinceEpoch;
        await captureStore.markCaptured(capturedAt, captureDate: today);
        final failedPost = DailyBiometricsSync.withDeps(
          store: captureStore,
          ownerProvider: () async => email,
          rowPoster: (rows) async {
            expect(rows.map((row) => row['restingHrBpm']), [65]);
            return false;
          },
          fetcher: () async => const [],
        );
        expect(await recordFakePost(captureStore, capturedAt,
            failedPost.syncAfterCapture), isFalse);
        await foreground.recordWearPushOutcome(
          outcomeCode: 'sent',
          atMs: capturedAt + 1,
        );

        final posted = <Object?>[];
        Future<WatchRefreshResult> askWith(HealthHistoryStore watch) async {
          final biometrics = DailyBiometricsSync.withDeps(
            store: watch,
            ownerProvider: () async => email,
            rowPoster: (rows) async {
              posted.addAll(rows.map((row) => row['restingHrBpm']));
              return true;
            },
            fetcher: () async => const [],
          );
          return sync(store: watch).answerWatchRefresh(
            inputData: askFor(),
            runCapture: captureSeam(),
            postBiometrics: biometrics.syncAfterCapture,
          );
        }

        final first = await askWith(historyWith());
        final completion = await captureStore.readCaptureCompletion();
        final second = await askWith(historyWith());
        expect(captureCalls, 0);
        expect(completion?.completedAtMs, capturedAt);
        if (posted.isNotEmpty) {
          expect(posted, [65], reason: 'receipt ${completion?.postCode}; '
              'next ask ${second.outcome}');
          expect(first.outcome, watchRefreshOutcomePostRepair);
          expect(completion?.postCode, watchRefreshPostSent);
          expect(second.outcome, watchRefreshOutcomeAnswerOnly);
        } else {
          expect(first.outcome, watchRefreshOutcomeIncompleteRepair);
          expect(completion?.postCode, watchRefreshPostFailed);
          expect(second.outcome, watchRefreshOutcomeIncompleteRepair);

          // The capture's own snapshot becomes available on disk again.
          // A watch worker that kept 60 can repair from it without adopting it.
          final warmWatch = historyWith();
          await warmWatch.warmFromDisk(currentEmail: email);
          await captureStore.persist();
          final repaired = await askWith(warmWatch);
          expect(captureCalls, 0);
          expect(posted, [65]);
          expect((await warmWatch.readDay(today))?.restingHrBpm, 60);
          expect(repaired.outcome, watchRefreshOutcomePostRepair);
          expect((await captureStore.readCaptureCompletion())?.postCode,
              watchRefreshPostSent);
          expect((await askWith(historyWith())).outcome,
              watchRefreshOutcomeAnswerOnly);
          expect(posted, [65]);
        }
      },
    );

    group('POST repair receipt', () {
      const completionKey = 'health_capture_completion_v1';
      late Future<http.Response> Function(http.Request) handleRequest;
      // The production sync singleton keeps its client across tests.
      final client = MockClient((request) => handleRequest(request));
      tearDownAll(client.close);

      const replacements = <String, MapEntry<String, Object>?>{
        'preserves a matching capture': null,
        'rejects a swapped row digest':
            MapEntry('rowsDigest', 'replacement-digest'),
        'rejects a swapped intended date': MapEntry('date', '2026-12-06'),
        'rejects a swapped completion time': MapEntry('completedAtMs', 1),
      };
      for (final MapEntry(key: name, value: replacement) in replacements.entries) {
        test(name, () async {
          const storage = FlutterSecureStorage();
          await storage.write(key: 'auth_token', value: 'test-token');
          final capture = HealthHistoryStore.instance;
          capture.debugReset();
          addTearDown(capture.debugReset);
          await capture.warmFromDisk(currentEmail: email);
          await capture.mergeRefresh([
            const DailyBiometrics(date: today, restingHrBpm: 65),
          ]);
          final capturedAt = now.subtract(const Duration(minutes: 1))
              .millisecondsSinceEpoch;
          await capture.markCaptured(capturedAt, captureDate: today);
          await capture.recordCapturePost(
            stamp: capture.ownerStamp,
            captureAtMs: capturedAt,
            sent: false,
            atMs: capturedAt,
          );

          final posted = <Object?>[];
          handleRequest = (request) async {
            expect(request.url.path, '/api/sync/daily-biometrics');
            if (request.method == 'GET') {
              return http.Response('{"days":[]}', 200);
            }
            expect(request.method, 'POST');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final rows = body['days'] as List<dynamic>;
            posted.add(rows.map((row) => row['restingHrBpm']).toList());
            if (replacement != null) {
              // Replace exactly one field after the old rows reached HTTP.
              // The completion record lives in the encrypted file
              // cache since the Dec 25, 2026 hotfix (in tests, its
              // in-memory record map), so the behind-the-store's-back
              // tamper goes through that backend, not secure storage.
              final raw = (await EncryptedFileCache.instance
                  .read(completionKey))!;
              final completion = jsonDecode(raw) as Map<String, dynamic>;
              completion[replacement.key] = replacement.value;
              await EncryptedFileCache.instance
                  .write(completionKey, jsonEncode(completion));
            }
            return http.Response('{"synced":1}', 200);
          };

          Future<WatchRefreshResult> ask() => http.runWithClient(
                () => sync(store: HealthHistoryStore.testInstance())
                    .answerWatchRefresh(
                  inputData: askFor(),
                  runCapture: () async => throw StateError('unexpected capture'),
                ),
                () => client,
              );

          final result = await ask();
          expect(posted, [
            [65]
          ]);
          expect(result.postCode, watchRefreshPostSent,
              reason: 'the HTTP POST succeeded');

          final fresh = HealthHistoryStore.testInstance();
          await fresh.warmFromDisk(currentEmail: email);
          final completion = await fresh.readCaptureCompletion();
          if (replacement != null) {
            expect(completion?.postCode, watchRefreshPostFailed);
            expect(fresh.watchRefreshLastPost?.code,
                isNot(watchRefreshPostSent));
          } else {
            expect(completion?.postCode, watchRefreshPostSent);
            expect(fresh.watchRefreshLastPost,
                (code: watchRefreshPostSent, captureAtMs: capturedAt));
            expect((await ask()).outcome, watchRefreshOutcomeAnswerOnly);
            expect(posted, [
              [65]
            ]);
          }
        });
      }
    });

    test(
      'a receipt for an older capture cannot certify a new completion',
      () async {
        final older = now.subtract(const Duration(minutes: 2));
        await history.markCaptured(
          older.millisecondsSinceEpoch,
          captureDate: today,
        );
        await history.markCaptured(
          now.millisecondsSinceEpoch,
          captureDate: today,
        );
        await history.recordWatchRefreshOutcome(
          outcomeCode: watchRefreshOutcomePostRepair,
          captureCode: watchRefreshCaptureSkipped,
          postCode: watchRefreshPostSent,
          captureAtMs: older.millisecondsSinceEpoch,
          atMs: now.millisecondsSinceEpoch,
        );
        final result = await sync().answerWatchRefresh(
          inputData: askFor(),
          runCapture: captureSeam(),
          postBiometrics: postSeam(),
        );
        expect(result.outcome, watchRefreshOutcomePostRepair);
        expect(captureCalls, 0);
        expect(postCalls, 1);
        expect(
          (await history.readCaptureCompletion())?.postCode,
          watchRefreshPostSent,
        );
      },
    );

    test('a capture that did not run: no post, no push, no ack, recorded',
        () async {
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(ran: false),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 1);
      expect(postCalls, 0);
      expect(pushes, isEmpty);
      expect(acks, isEmpty);
      expect(result.outcome, watchRefreshOutcomeCaptureFailed);
      expect(record()?.errorCode, watchRefreshOutcomeCaptureFailed);
      expect(record()?.captureCode, watchRefreshCaptureFailed);
    });

    test('a throwing capture or post seam never throws out of the run',
        () async {
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: () async => throw StateError('capture'),
        postBiometrics: postSeam(),
      );
      expect(result.outcome, watchRefreshOutcomeCaptureFailed);
      final second = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(post: () async {
          await Future<void>.delayed(Duration.zero);
          throw StateError('post');
        }),
        postBiometrics: ({repair}) async => throw StateError('post'),
      );
      expect(second.outcome, watchRefreshOutcomeIncompletePost);
      expect(second.postCode, watchRefreshPostFailed);
    });

    test('no session: answers nothing, records the push\'s none-session code',
        () async {
      FlutterSecureStorage.setMockInitialValues({});
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 0);
      expect(postCalls, 0);
      expect(pushes, isEmpty);
      expect(acks, isEmpty);
      expect(result.outcome, wearPushOutcomeNoneSession);
      expect(record()?.errorCode, wearPushOutcomeNoneSession);
    });

    test(
        'owner conflict (the history store cannot be bound to the '
        'session account): answers nothing, records none-owner', () async {
      // The store's warm re-decides its binding against the session
      // account (B3: foreign data wiped, never served), so a live
      // conflict is a store the warm could not bind — here a
      // storage read that fails, leaving it unwarmed and unowned.
      var failRead = true;
      history = HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async {
            if (failRead) throw StateError('storage');
            return historyValues[k];
          },
          write: (k, v) async => historyValues[k] = v,
          delete: (k) async => historyValues.remove(k),
        );
      final result = await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      expect(captureCalls, 0);
      expect(postCalls, 0);
      expect(pushes, isEmpty);
      expect(acks, isEmpty);
      expect(result.outcome, wearPushOutcomeNoneOwner);
      failRead = false;
    });

    test('the watchRefresh record persists (readable by a fresh isolate)',
        () async {
      await sync().answerWatchRefresh(
        inputData: askFor(),
        runCapture: captureSeam(),
        postBiometrics: postSeam(),
      );
      final fresh = historyWith();
      await fresh.warmFromDisk(currentEmail: email);
      final held = fresh.lastCaptureDiagnostics[watchRefreshDiagnosticsKey];
      expect(held?.errorCode, watchRefreshOutcomeFull);
      expect(held?.postCode, watchRefreshPostSent);
      expect(fresh.watchRefreshLastPost?.code, watchRefreshPostSent);
    });
  });

  group('dispatcher route', () {
    test('the task name is watchRefreshToday', () {
      expect(watchRefreshTaskName, 'watchRefreshToday');
    });

    test(
        'loads the day boundary first, then answers with the task input '
        'data; an ask failure never fails the task', () async {
      final order = <String>[];
      Map<String, dynamic>? seen;
      await runWatchRefreshTask(
        {'version': '1', 'date': today, 'sourceNodeId': node},
        loadBoundary: () async => order.add('boundary'),
        answer: (inputData) async {
          order.add('answer');
          seen = inputData;
        },
      );
      expect(order, ['boundary', 'answer']);
      expect(seen?['sourceNodeId'], node);

      await runWatchRefreshTask(
        const {},
        loadBoundary: () async => throw StateError('boundary'),
        answer: (_) async => throw StateError('answer'),
      );
    });
  });
}

class _NoopNotifier implements DailyScoreReadyNotifier {
  @override
  Future<void> showScoreReady(String date, {int? score}) async {}
}

class _FailingRecheck extends SessionStore {
  _FailingRecheck(this.email);
  final String email;
  int reads = 0;

  @override
  Future<String?> readEmail() async {
    if (reads++ > 0) throw StateError('secure storage unavailable');
    return email;
  }
}

class _CaptureHc extends HealthConnectService {
  _CaptureHc({this.beforeRestingRead, this.restingHistory = const []});
  final Future<void> Function()? beforeRestingRead;
  final List<({String date, int bpm})> restingHistory;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async {
    await beforeRestingRead?.call();
    return restingHistory;
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async => const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)? onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async => const HcReadOutcome(value: []);
}
