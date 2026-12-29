# App optimization baseline

Measured on local main `2ea96d77` in the task 51 worktree. The workload follows the PR #447 optimization proposal in `d3f4449c`. The [reproduction appendix](task-51.md#reproduction-appendix) includes the temporary Dart test, fixture fields and commands. Flutter 3.47.7 (SDK version file), Linux host, UTC, Flutter test VM. No device, live backend or personal data.

The inputs are the first 30 and 1,095 consecutive dates starting 2025-11-20 from the repository's dense history fixture. Three years means three 365-day years here. The fixture uses calendar labels independent of the synthetic peak timestamps. Each day includes positive biometric readings and five spike events. The long account is a scaling stress test. Daily imports, reports and offline edits are deliberate fixture choices, not estimates of typical usage.

**Main findings.** Both account sizes lost the stale edit and the edit with the injected exception on reload. Changing owners deleted A’s local history. Neither result depends on interpreting the public save response. Among observed writes, the one-day Heart cache was largest for the short account (41,863 bytes) and history was largest for the long account (601,318 bytes). The larger Energy Battery value below comes from serialization alone.

## Largest serialized values

Bytes are `utf8.encode(value).length` of the JSON string, excluding encryption, file headers, platform storage and heap overhead. The probe keeps the maximum by key across both initial population and subsequent edits within each independent run.

**Store writes.** History uses a temporary encrypted file and counts successful fenced payloads. Other rows use the production store with a map-backed write hook. Each row gives the largest single value observed for that store.

| Store key | 30 days | 3 years | Input |
|---|---:|---:|---|
| health_history_store_v1 | 17,108 | 601,318 | Dense union after the score burst |
| heart_data_cache_v1 | 41,863 | 41,863 | Last day, one reading per minute at 70 bpm |
| home_data_cache_v1 | 277 | 281 | Current and best streak equal to account days |
| labs_offline_cache_v1 | 1,436 | 49,361 | Reports list, date as ID and draw date |
| habit_log_outbox_v1 | 2,652 | 95,307 | One pending walk check-in per date |
| summary_completion_journal_v1 | 656 | 656 | Daily completion, pruned by record() |
| offline_sync_snapshot_v1 | 4,166 | 147,941 | Daily entry and note string via saveNotesRows and savePull |

The probe checked that the written snapshot contained a note for every date. Independent compact Python encoding of the same fields reproduced both lengths.

**Serialization fixtures.** These are measured byte lengths of synthetic JSON envelopes. No disk write, admission check, retention policy or hydration is implied. Dart fixtures use model `toJson()` for the rows and the store's envelope shape. Battery uses the sample-pair layout directly. Python fixtures use compact JSON of ASCII fields from the indicated writer. Each fixture encodes one complete value per account. These are especially sensitive to sample frequency, text length and queue depth.

| Store | 30 days | 3 years | Encoder and workload |
|---|---:|---:|---|
| Energy Battery | 164,749 | 6,008,404 | Dart, 70 bpm every five minutes, samples only, no summaries or features |
| Runs | 12,399 | 451,179 | Dart, daily GPX metadata without route, splits or HR series |
| Workout sync | 1,690 | 60,265 | Dart, linked entry per day, no summaries |
| Water | 4,861 | 166,741 | Dart, daily 250 ml entry and dirty ID |
| Migraine attacks | 7,474 | 270,529 | Dart, one ended attack per date |
| Log entry outbox | 4,874 | 175,274 | Dart, pending local note per day |
| Medication change outbox | 5,201 | 188,381 | Dart, daily delete event |
| Daily score sync | 10,212 | 371,247 | Python, one pending score record per day |
| Quick Log cache | 845 | 845 | Python, last five suggestions |
| Weekly report archive | 781 | 40,301 | Python, complete Monday–Sunday windows, metadata only |
| Knowledge documents | 2,122 | 76,426 | Python, 2,048 ASCII characters every 30 days |
| Food encyclopedia | 3,391 | 123,736 | Python, one new key with one topic per day |

Coverage is limited to the listed stores. Unseeded values such as settings, onboarding, coach memory, other feature preferences, native Wear queues, heart day files, maps and media have no measured maximum here. The largest fixture is Battery. The largest observed long-account store write is history. Neither establishes a device limit.

## Collection peaks

| Observed collection | 30 days | 3 years |
|---|---:|---:|
| Fresh history readAll map, date keys | 30 | 1,095 |
| Spike objects across those rows | 150 | 5,475 |
| Sync input and returned server fixture, days each | 30 | 1,095 |
| Bulk list after priority post, derived | 29 | 1,094 |
| Largest outgoing rowPoster list | 29 | 50 |
| Pending habit list before any delivery | 30 | 1,095 |

A new store warmed from the seeded file. The probe counted map entries and summed nested spike-list lengths. These are full-load high-water observations at the public boundary. In `DailyBiometricsSync.syncAfterCapture()`, the ordinary pass materializes all dates via `readAll().values.toList()`. Both passes returned true. After the first successful post, `daily_biometrics_sync.dart:607` copies `rows.skip(1).toList()`. The bulk lengths follow from the measured input minus that one row. The accepting row poster logged every batch length. The short pass sent 1 then 29. The long pass sent 1, then 21 batches of 50, then 44. The fetch callback ran for both and supplied all seeded days for gap filling. The pending count came separately from `pending(owner: a)`. Chunking bounds outbound lists while the full series remains materialized.

This measures one complete daily biometrics pass with fake transport. Whole-app sync, transient decoder copies, simultaneous isolate allocations, heap and RSS peaks were not measured. The fixture itself keeps additional lists and stores alive, so summing these counts would misrepresent live memory.

## Edit burst and recovery

| Observed during burst | 30 days | 3 years |
|---|---:|---:|
| Calls / true responses | 10 / 10 | 10 / 10 |
| Non-null fenced commits | 8 | 8 |
| Null fenced results | 1 | 1 |
| Thrown writes | 1 | 1 |
| Expected scores matching fresh load | 8 / 10 | 8 / 10 |

Two independently warmed stores shared one real file-backed `EncryptedFileCache.forTesting`. Both used `fenceFor`, `snapshotFor: cache.readSnapshot` and an instrumented `writeFenced`. Counters reset after sync. The deterministic burst awaited each edit without delays, targeting successive dates with scores 70 through 79. The first store advanced the generation. The second attempted score 71 with its stale fence. The cache returned null. For the last edit the write hook injected a FileSystemException before cache dispatch, counted it and rethrew. This exercises the store's exception path without claiming a physical disk fault. The other calls delegated to the real cache and counted its returned fence directly.

A fresh store read **70, missing, 72, 73, 74, 75, 76, 77, 78, missing** in both runs. The exception came last so a later snapshot could not mask the failed save. At `health_history_store.dart:3096–3097`, `persistScore` awaits `persist()` and discards its false result before returning true. Its boolean describes accepting the in-memory edit and cannot confirm durability. The two failures per burst were induced, so this is a detection check, not a field failure rate.

## Account switch with retained history

**A’s history was absent both while B was active and after returning to A.** A had 17,108 and 601,318 UTF-8 bytes respectively before the switch. The probe retained an independent reference map and the exact decrypted string, called `clearIfOwnerMismatch` for B without logout or manual deletion, then read the same key. Both reads returned null and neither equaled A's saved string. B saw zero dates in each run. On reclaiming A, both values were still absent. A fresh store returned zero dates in each case. Comparing each original date's JSON with the reloaded row yielded **0 of 30** and **0 of 1,095** matches. No server refill or fixture restoration intervened.

The shared-key wipe in `HealthHistoryStore._clearForOwner` (`health_history_store.dart:1428–1440`) explains the result. Isolation held. Local retention did not. This is a store-level switch, with no conclusion about recovery from a remote account.

## Startup

| Account and state | First frame | Usable Home |
|---|---|---|
| 30 days cold | Unavailable | Unavailable |
| 30 days warm | Unavailable | Unavailable |
| 3 years cold | Unavailable | Unavailable |
| 3 years warm | Unavailable | Unavailable |

The host had no adb on PATH or /dev/kvm. The test runner pumps widgets under a test binding and did not launch a provisioned app process. No representative launch-to-frame or interactive Home trace was obtained. For a repeat, preserve the seeded disk, start a stopped process for cold and resume a backgrounded process for warm. Time from the respective launch or resume request to the first presented frame and to a populated account-correct Home accepting a navigation tap. Keep process state and account size separate. Test runner elapsed time is unsuitable for either metric.

## Remaining risk checks

- **Tools tab.** `tools_tab_restore_test.dart` exercised query and scroll restoration on remount and discarded the query after a shell account change. The widget tests logged unavailable Health Connect status. They do not establish peak memory or reproduce an OS kill with a large account.
- **Offline queues.** The habit probe left 30 and 1,095 pending items after staging distinct dates. `habits_offline_first_test.dart` covered a failed durable write, late delivery after a newer edit, and pending overlay. Large queues still rewrite a single value. The other outbox byte fixtures do not test drain, replay or acknowledgement.
- **Zero-only Health Connect.** Every biometric zero is a failed read. `heart_rollover_zero_test.dart` V3 and V3b injected only zero readings and checked no freshness, cache save, final verdict or coverage advance. `daily_score_zero_read_r1_test.dart` checked missing components and baseline exclusion. These injected paths do not certify every provider adapter. In particular, check a mixed window in `health_history_sync.dart:1554–1573,1681–1696` before treating a successful fetch as per-date coverage. A zero-only date must stay due for retry and preserve the last good reading even if a neighboring date has valid samples.
- **Process death mid-write.** `encrypted_file_cache_test.dart` and `encrypted_file_cache_v2_test.dart` exercised truncation, failed migration rename, abandoned temporary files and stale writes. Truncation read as a miss, failed migration retained the legacy copy, and a subsequent commit swept abandoned temps. No OS process was killed during a write. To close this gap, kill before and after atomic rename, reopen independently and compare the complete old or new payload, owner and fence. A thrown hook alone cannot prove crash durability.

## Validation

- The completed full-suite log for this worktree (`/tmp/full51`, expanded Flutter test output from `flutter/test/`) ended at **7,307 passed, 20 skipped** with “All tests passed!”. Fourteen skips explicitly required a zone with US daylight-saving transitions. The other six were capture or map tests. This count comes from the existing run, separate from the probe replay.
- The focused command in the appendix reported **102 passed** (two account probes and 100 repository tests). Its counts overlap the full suite. The replay matched every line of the recorded Dart observations. Running the Python block independently reproduced all supplemental sizes.
- Replaying the two time-sensitive files from `flutter/` with `TZ=America/Denver flutter test --no-pub -r expanded test/a1_dst_regression_test.dart test/tabs_day_dst_anchor_test.dart` gave **16 passed** including the previously skipped daylight-saving cases. Do not add the entire rerun to the suite count.
- After removing the temporary probe, `flutter analyze --no-pub` from `flutter/` reported **no issues**.

## Reproduction appendix

From `flutter/`, resolve with `flutter pub get --offline`. Save the Dart block temporarily as `probe51.dart`. Run the following focused command, then remove the temporary file before static analysis. The checks print observations. A passing probe means the measurement ran, including when it detected lost edits or retention failure.

```sh
flutter test --no-pub -r expanded probe51.dart test/tools_tab_restore_test.dart test/habits_offline_first_test.dart test/daily_score_zero_read_r1_test.dart test/heart_rollover_zero_test.dart test/encrypted_file_cache*_test.dart
```

### Probe output

```text
fetch 30
30 load=30 events=150 sync=true batches=[1, 29] pending=30 sizes={labs_offline_cache_v1: 1436, home_data_cache_v1: 277, heart_data_cache_v1: 41863, offline_sync_snapshot_v1: 4166, habit_log_outbox_v1: 2652, summary_completion_journal_v1: 656, battery: 164749, runs: 12399, workout: 1690, water: 4861, migraine: 7474, log: 4874, med: 5201, health_history_store_v1: 16580}
30 ok=8 reject=1 errors=1 flags=[true, true, true, true, true, true, true, true, true, true] scores=[70, null, 72, 73, 74, 75, 76, 77, 78, null] sizes={labs_offline_cache_v1: 1436, home_data_cache_v1: 277, heart_data_cache_v1: 41863, offline_sync_snapshot_v1: 4166, habit_log_outbox_v1: 2652, summary_completion_journal_v1: 656, battery: 164749, runs: 12399, workout: 1690, water: 4861, migraine: 7474, log: 4874, med: 5201, health_history_store_v1: 17108}
30 before=17108 B=0 during=false absent=true back=0 after=false absent=true matched=0
fetch 1095
1095 load=1095 events=5475 sync=true batches=[1, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 44] pending=1095 sizes={labs_offline_cache_v1: 49361, home_data_cache_v1: 281, heart_data_cache_v1: 41863, offline_sync_snapshot_v1: 147941, habit_log_outbox_v1: 95307, summary_completion_journal_v1: 656, battery: 6008404, runs: 451179, workout: 60265, water: 166741, migraine: 270529, log: 175274, med: 188381, health_history_store_v1: 600790}
1095 ok=8 reject=1 errors=1 flags=[true, true, true, true, true, true, true, true, true, true] scores=[70, null, 72, 73, 74, 75, 76, 77, 78, null] sizes={labs_offline_cache_v1: 49361, home_data_cache_v1: 281, heart_data_cache_v1: 41863, offline_sync_snapshot_v1: 147941, habit_log_outbox_v1: 95307, summary_completion_journal_v1: 656, battery: 6008404, runs: 451179, workout: 60265, water: 166741, migraine: 270529, log: 175274, med: 188381, health_history_store_v1: 601318}
1095 before=601318 B=0 during=false absent=true back=0 after=false absent=true matched=0
```

### Temporary Flutter probe

Adapted from test/encrypted_file_cache_history_store_test.dart. Explanatory comments from the source fixture are omitted.

```dart
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/medication_change_events.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/labs_offline_cache.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';

import "dart:convert";

import "package:flutter_secure_storage/flutter_secure_storage.dart";

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSpikeEvent, HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart';

class _Legacy {
  final Map<String, String> values = {};
  int maxWriteLength = 0;

  Future<String?> read(String key) async => values[key];

  Future<void> write(String key, String value) async {
    if (value.length > maxWriteLength) maxWriteLength = value.length;
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  late Directory dir;
  late _Legacy legacy;

  EncryptedFileCache buildCache() => EncryptedFileCache.forTesting(
    legacyRead: legacy.read,
    legacyWrite: legacy.write,
    legacyDelete: legacy.delete,
    directoryProvider: () async => dir,
  );

  List<DailyBiometrics> denseDays(int count) {
    final base = DateTime(2025, 11, 20);
    return [
      for (var i = 0; i < count; i++)
        DailyBiometrics(
          date: _ds(base.add(Duration(days: i))),
          restingHrBpm: 55 + (i % 12),
          sleepMinutes: 380 + (i % 90),
          deepSleepMinutes: 60 + (i % 40),
          caloriesKcal: 1700 + (i % 500),
          hrvRmssdMs: (35 + (i % 25)).toDouble(),
          spikeCount: 20 + (i % 60),
          maxHrBpm: 130 + (i % 40),
          maxHrAtMs: 1760000000000 + i * 86400000,
          minutesOver100: 30 + (i % 120),
          minutesOver120: 5 + (i % 40),
          spikeEvents: [
            for (var e = 0; e < 5; e++)
              HrSpikeEvent(
                startMs: 1760000000000 + i * 86400000 + e * 3600000,
                peakBpm: 125 + ((i + e) % 45),
                durationMinutes: 3 + ((i + e) % 20),
              ),
          ],
        ),
    ];
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_history_test');
    legacy = _Legacy();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  for (final n in [30, 1095]) {
    test('size $n', () async {
      const a = 'a@example.com', key = HealthHistoryStore.storageKey;
      final days = denseDays(n), c = buildCache();
      final sizes = <String, int>{};
      void measure(String k, String v) {
        final b = utf8.encode(v).length;
        if (b > (sizes[k] ?? 0)) sizes[k] = b;
      }

      Future<void> save(String k, String v) async {
        measure(k, v);
        legacy.values[k] = v;
      }

      FlutterSecureStorage.setMockInitialValues({});
      PatternsCacheSession.debugInProcessLocks = true;
      await SessionStore().saveAuthenticatedSession(
        token: 'token',
        refreshToken: 'refresh',
        email: a,
      );
      LabsOfflineCache.debugSetStorage(
        read: legacy.read,
        write: save,
        delete: legacy.delete,
      );
      await LabsOfflineCache.record(
        await LabsOfflineCache.capture(),
        '/api/labs/reports',
        {
          'reports': [
            for (final d in days) {'id': d.date, 'draw_date': d.date},
          ],
        },
        isLatest: () => true,
      );
      final t = DateTime.parse(days.last.date);
      final h = HomeDataCache.instance;
      h.debugReset();
      h.debugSetStore(read: legacy.read, write: save, delete: legacy.delete);
      await h.warmFromDisk(currentEmail: a);
      h.applyStreak(n, n, ownerEmail: a, now: t);
      await h.persist(publishWidget: false);
      final heart = HeartDataCache.instance;
      heart.debugReset();
      heart.debugSetStore(
        read: legacy.read,
        write: save,
        delete: legacy.delete,
      );
      heart.apply(
        days.last.date,
        [
          for (int i = 0; i < 1440; i++)
            HrSample(timeMs: t.millisecondsSinceEpoch + i * 60000, bpm: 70),
        ],
        now: t,
        ownerEmail: a,
      );
      await heart.persist();
      final o = OfflineSyncSnapshot.testInstance(),
          q = HabitLogOutbox.testInstance(),
          j = SummaryCompletionJournal.testInstance();
      for (final dynamic s in [o, q, j]) {
        s.debugSetStore(read: legacy.read, write: save, delete: legacy.delete);
      }
      await o.saveNotesRows([
        {'name': '__user_notes__', 'items': [for (final d in days) '${d.date} sample']},
      ], owner: a);
      await o.savePull({'entries': [
        for (final d in days)
          {'id': d.date, 'categoryId': 'note', 'body': 'sample', 'chips': '',
           'manualText': 'sample', 'timestamp': DateTime.parse(d.date).millisecondsSinceEpoch},
      ]}, owner: a);
      expect(jsonDecode(legacy.values['offline_sync_snapshot_v1']!)['notesRows'].single['items'].length, n);

      for (final d in days) {
        final at = DateTime.parse(d.date);
        await q.stage(
          PendingHabitLog(
            habitId: 'h',
            title: 'walk',
            date: d.date,
            completed: true,
            at: at,
          ),
          owner: a,
        );
        await j.record(d.date, at, owner: a);
      }
      int ok = 0, reject = 0, errors = 0;
      bool fail = false;
      HealthHistoryStore make() {
        final s = HealthHistoryStore.testInstance();
        s.debugSetStore(
          read: c.read,
          write: c.write,
          delete: c.delete,
          fenceFor: c.fenceFor,
          snapshotFor: c.readSnapshot,
          writeFenced: (k, v, f) async {
            try {
              if (fail) throw const FileSystemException('injected');
              final result = await c.writeFenced(k, v, f);
              if (result == null) {
                reject++;
              } else {
                ok++;
                measure(k, v);
              }
              return result;
            } catch (_) {
              errors++;
              rethrow;
            }
          },
        );
        return s;
      }

      final seed = make();
      final dates = days.map((d) => d.date).toList();
      int ms(String d) => DateTime.parse(d).millisecondsSinceEpoch;
      void blob(String k, Map<String, dynamic> data) =>
          measure(k, jsonEncode({'ownerEmail': a, ...data}));
      blob('battery', {
        'persistedGeneration': 1,
        'days': {},
        'live': {},
        'samples': {
          for (final d in dates)
            d: [
              for (int i = 0; i < 1440; i += 5) [ms(d) + 60000 * i, 70],
            ],
        },
        'features': {},
        'startOverrides': {},
        'calibration': null,
      });
      blob('runs', {
        'runs': {
          for (final d in dates)
            d: RunRecord(
              id: d,
              sourceFormat: 'gpx',
              sourceFileName: 'run.gpx',
              fileSha256: 'a' * 64,
              fingerprint: d,
              title: 'run',
              sportLabel: 'run',
              startMs: ms(d),
              endMs: ms(d) + 600000,
              elapsedSec: 600,
              movingSec: 600,
              distanceMeters: 1500,
              paceSecPerMile: null,
              avgHrBpm: 110,
              maxHrBpm: 130,
              calories: 100,
              elevationGainM: null,
              hrSeries: [],
              entryId: null,
              entryLinkState: null,
              importedAtMs: ms(d),
            ).toJson(),
        },
      });
      blob('workout', {
        'links': {
          for (final d in dates)
            d: WorkoutLink(state: WorkoutLinkState.linked, entryId: d).toJson(),
        },
      });
      blob('water', {
        'v': 1,
        'settings': const WaterSettings().toJson(),
        'entries': [
          for (final d in dates)
            WaterEntry(
              id: d,
              timestampMs: ms(d),
              tabsDay: d,
              amountMl: 250,
              amountSource: AmountSource.stated,
              drinkType: DrinkType.values.first,
              sourceRoute: RouteSource.waterScreen,
              updatedAt: ms(d),
            ).toJson(),
        ],
        'goals': {},
        'dismissed': {},
        'dirty': dates,
        'reminderFires': [],
        'goalHitDays': [],
      });
      blob('migraine', {
        'attacks': [
          for (final d in dates)
            MigraineAttack(
              id: ms(d),
              startTimestamp: ms(d),
              endTimestamp: ms(d) + 600000,
              updatedAt: ms(d) + 600000,
              painPeak: 5,
              reliefRating: 3,
              pressureAtStartHpa: 1010,
            ).toJson(),
        ],
        'activeAttackId': null,
      });
      blob('log', {
        'nextIdHighWater': ms(dates.last),
        'records': [
          for (final d in dates)
            LogEntryOutboxRecord(
              entry: QuickLogEntry(
                id: d,
                categoryId: 'note',
                body: 'sample',
                chips: '',
                manualText: 'sample',
                timestamp: ms(d),
              ),
              serverKnown: false,
            ).toJson(),
        ],
      });
      blob('med', {
        'events': [
          for (final d in dates)
            MedicationChangeEvent(
              id: d,
              medId: d,
              medName: 'sample',
              type: 'delete',
              oldSnapshot: null,
              newSnapshot: null,
              effectiveDate: d,
              recordedAt: ms(d),
              source: 'manual',
            ).toJson(),
        ],
      });
      await seed.clearIfOwnerMismatch(a);
      await seed.mergeRefresh(days);
      final x = make(), y = make();
      final loaded = await x.readAll();
      expect(loaded.length, n);
      await y.readAll();
      final batches = <int>[];
      final sync = DailyBiometricsSync.withDeps(
        store: x,
        rowPoster: (rows) async {
          batches.add(rows.length);
          return true;
        },
        fetcher: () async {
          print("fetch $n");
          return days;
        },
        ownerProvider: () async => a,
      );
      print(
        '$n load=${loaded.length} events=${loaded.values.fold<int>(0, (v, d) => v + (d.spikeEvents?.length ?? 0))} sync=${await sync.syncAfterCapture()} batches=$batches pending=${(await q.pending(owner: a)).length} sizes=$sizes',
      );
      ok = reject = errors = 0;
      final flags = <bool>[];
      for (int i = 0; i < 10; i++) {
        fail = i == 9;
        flags.add(
          await (i == 1 ? y : x).persistScore(
            days[i].date,
            dailyScore: 70 + i,
            scoreSleep: 75,
            scoreHrv: 76,
            scoreRestingHr: 77,
          ),
        );
      }
      fail = false;
      final z = make();
      final rows = await z.readAll();
      print(
        '$n ok=$ok reject=$reject errors=$errors flags=$flags scores=${days.take(10).map((d) => rows[d.date]?.dailyScore).toList()} sizes=$sizes',
      );
      expect([ok, reject, errors], [8, 1, 1]);
      for (int i = 0; i < 10; i++) {
        expect(rows[days[i].date]?.dailyScore, i == 1 || i == 9 ? null : 70 + i);
      }
      expect(rows.length, n);
      final before = await c.read(key);
      expect(before, isNotNull);
      await z.clearIfOwnerMismatch('b@example.com');
      final during = await c.read(key);
      final b = await z.readAll();
      await z.clearIfOwnerMismatch(a);
      final after = await c.read(key);
      final back = await make().readAll();
      print(
        '$n before=${utf8.encode(before!).length} B=${b.length} during=${during == before} absent=${during == null} back=${back.length} after=${after == before} absent=${after == null} matched=${rows.entries.where((e) => jsonEncode(e.value.toJson()) == jsonEncode(back[e.key]?.toJson())).length}',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
```

### Supplemental envelope measurements

Run with Python 3. These mirror the JSON shapes in offline_sync.dart, quick_log_cache.dart, weekly_report.dart, knowledge_documents.dart, food_screen.dart and daily_score_sync.dart.

```python
from datetime import date,timedelta
import json
a='a@example.com'
def ms(d): return (date.fromisoformat(d)-date(1970,1,1)).days*86400000
for n in (30,1095):
    dates=[str(date(2025,11,20)+timedelta(days=i)) for i in range(n)]
    def emit(k,v): print(n,k,len(json.dumps(v,separators=(',',':')).encode()))
    entries=[dict(id=d,categoryId='note',body='sample',chips='',manualText='sample',timestamp=ms(d)) for d in dates]
    emit('offline',dict(ownerEmail=a,entries=entries,notesRows=[dict(name='__user_notes__',items=[d+' sample' for d in dates])],savedAt=ms(dates[-1])))
    emit('quick',dict(ownerEmail=a,fetchedAt=dates[-1]+'T00:00:00.000',categoriesLoaded=False,categories=[],recentsLoaded=True,recents=entries[-5:],todayCount=1,countDate=dates[-1],membershipKnown=False,isUnlimited=False,membershipVerifiedAt=None,isAdmin=False))
    emit('weekly',[dict(weekStart=dates[i],weekEnd=dates[i+6],generatedAtMs=ms(dates[i+6]),fileName=dates[i]+'.pdf',savedPath=None,label='Complete',blockedSections=[],dailyScoreDays=7,sleepNights=7,loggedDays=7,completeDays=7,avgScoreCompleteDays=78.0) for i in range(4,n-6,7)])
    emit('documents',dict(owner=a,texts={d:'x'*2048 for d in dates[::30]},failed=[],empty=[]))
    emit('food',{d:dict(foodName='item '+d,levels=[dict(topicName='sample',level='low',reasoning='sample')]) for d in dates})
    emit('scores',dict(ownerEmail=a,records=[dict(date=d,score=78,sleepScore=75,hrvScore=76,restingHrScore=77,asleepMinutes=420,sleepNeedMinutes=450,sleepBaselineMinutes=430,sleepNeedHalfRangeMinutes=30,hrvMs=45,hrvBaselineMs=44,hrvSeries=None,restingHrBpm=62,restingHrBaselineBpm=61,source='auto',algorithmVersion=1,computedAt=ms(d)) for d in dates]))
```
