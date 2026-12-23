import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';

/// Background Health Connect Sync (Dec 1, 2026, DESIGN §§1–2):
/// the pure due-days computation and the coverage store.
///
/// Due rule (Cusp PAST_DAY_FINAL, adapted):
/// - no mark ⇒ due;
/// - today is always due;
/// - a past day is due until a successful read ≥ 24 h after its
///   day end has landed — that read closes it, and it is never
///   due again.
class FakeDisk {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  group('hcIsDue', () {
    final now = DateTime(2026, 12, 1, 12); // local noon, Dec 1
    const today = '2026-12-01';

    test('no mark is due (today and past)', () {
      expect(hcIsDue(date: today, markMs: null, now: now), isTrue);
      expect(hcIsDue(date: '2026-11-30', markMs: null, now: now), isTrue);
      expect(hcIsDue(date: '2026-08-01', markMs: null, now: now), isTrue);
    });

    test('today is always due, even with a fresh mark', () {
      expect(
        hcIsDue(
            date: today,
            markMs: now.millisecondsSinceEpoch,
            now: now),
        isTrue,
      );
    });

    test('a future day is never due', () {
      expect(hcIsDue(date: '2026-12-02', markMs: null, now: now), isFalse);
    });

    test(
        'past day read before day end + 24h is still due; read at '
        'or after it is closed', () {
      // Day 2026-11-29: ends Nov 30 00:00 local; final threshold
      // Dec 1 00:00 local.
      final threshold = hcFinalThresholdMs('2026-11-29', now)!;
      expect(
        DateTime.fromMillisecondsSinceEpoch(threshold),
        DateTime(2026, 12, 1),
      );
      // Read 1 ms before the threshold: not final, still due.
      expect(
        hcIsDue(date: '2026-11-29', markMs: threshold - 1, now: now),
        isTrue,
      );
      // Read exactly at the threshold: the final read has landed.
      expect(
        hcIsDue(date: '2026-11-29', markMs: threshold, now: now),
        isFalse,
      );
      // Read after the threshold: closed.
      expect(
        hcIsDue(date: '2026-11-29', markMs: threshold + 3600000, now: now),
        isFalse,
      );
    });

    test(
        'finality lifecycle: a day read the morning after it ends '
        'owes one final re-read, then closes', () {
      const day = '2026-11-28'; // ends Nov 29 00:00
      // First read Nov 29 08:00 — only 8h after day end.
      final firstRead = DateTime(2026, 11, 29, 8);
      expect(
        hcIsDue(
            date: day,
            markMs: firstRead.millisecondsSinceEpoch,
            now: DateTime(2026, 11, 29, 20)),
        isTrue,
        reason: 'read <24h after day end: still due',
      );
      // The final re-read lands Nov 30 09:00 — ≥24h after day end
      // (threshold Nov 30 00:00).
      final finalRead = DateTime(2026, 11, 30, 9);
      expect(
        hcIsDue(
            date: day,
            markMs: finalRead.millisecondsSinceEpoch,
            now: DateTime(2026, 12, 5, 12)),
        isFalse,
        reason: 'final read landed: closed for later passes',
      );
    });

    test(
        'a first read that itself lands ≥24h after day end closes '
        'the day immediately', () {
      // Day Nov 20 read for the first time on Dec 1: the read is
      // itself the final read.
      expect(
        hcIsDue(
            date: '2026-11-20',
            markMs: now.millisecondsSinceEpoch,
            now: now),
        isFalse,
      );
    });
  });

  group('hcDueDays / hcDueSpanDays / windows', () {
    final now = DateTime(2026, 12, 1, 12);

    test('empty coverage: the whole sweep is due, span = sweep', () {
      final due = hcDueDays(
          marks: const {}, type: 'restingHr', now: now, sweepDays: 180);
      expect(due, hasLength(180));
      expect(due.first, '2026-06-05');
      expect(due.last, '2026-12-01');
      expect(hcDueSpanDays(dueDays: due, now: now), 180);
    });

    test(
        'fully closed past days drop out; today + the not-yet-final '
        'yesterday remain', () {
      final readAt = DateTime(2026, 12, 1, 9).millisecondsSinceEpoch;
      // Every sweep day marked at readAt (a read this morning):
      // days ending ≥24h before it are closed; Nov 30 (ends
      // Dec 1 00:00, threshold Dec 2 00:00) is not final; today
      // is always due.
      final marks = <String, Map<String, int>>{
        for (final d in hcWindowDates(windowDays: 31, now: now))
          d: {'restingHr': readAt},
      };
      final due = hcDueDays(
          marks: marks, type: 'restingHr', now: now, sweepDays: 31);
      expect(due, ['2026-11-30', '2026-12-01']);
      expect(hcDueSpanDays(dueDays: due, now: now), 2);
    });

    test('marks for other types do not close this type', () {
      final readAt = DateTime(2026, 12, 1, 9).millisecondsSinceEpoch;
      final marks = <String, Map<String, int>>{
        for (final d in hcWindowDates(windowDays: 31, now: now))
          d: {'sleep': readAt},
      };
      final due = hcDueDays(
          marks: marks, type: 'restingHr', now: now, sweepDays: 31);
      expect(due, hasLength(31));
    });

    test('sweep windows keep the existing capture windows', () {
      expect(
        hcCoverageSweepDays('workouts',
            hrvBackfillComplete: true,
            spikeBackfillComplete: true,
            spikeBackfillDeferred: false),
        400,
      );
      expect(
        hcCoverageSweepDays('hrv',
            hrvBackfillComplete: false,
            spikeBackfillComplete: true,
            spikeBackfillDeferred: false),
        90,
      );
      expect(
        hcCoverageSweepDays('hrv',
            hrvBackfillComplete: true,
            spikeBackfillComplete: true,
            spikeBackfillDeferred: false),
        31,
      );
      expect(
        hcCoverageSweepDays('spikeCounts',
            hrvBackfillComplete: true,
            spikeBackfillComplete: false,
            spikeBackfillDeferred: false),
        180,
      );
      expect(
        hcCoverageSweepDays('spikeCounts',
            hrvBackfillComplete: true,
            spikeBackfillComplete: false,
            spikeBackfillDeferred: true),
        31,
      );
      expect(
        hcCoverageSweepDays('sleep',
            hrvBackfillComplete: true,
            spikeBackfillComplete: true,
            spikeBackfillDeferred: false),
        90,
      );
    });

    // Vera C-V1 regression: enumeration must be calendar-based.
    // Epoch subtraction (subtract(Duration(days: i))) skips the
    // 23-hour spring-forward day — 2026-03-08 in America/Denver —
    // and shifts every earlier date one slot. These assertions
    // only bite under a DST-observing local zone; verification
    // runs under TZ=America/Denver (under UTC pre- and post-fix
    // are indistinguishable).
    test('window enumeration contains the spring-forward day', () {
      final mar20 = DateTime(2026, 3, 20, 12);
      final dates = hcWindowDates(windowDays: 16, now: mar20);
      expect(dates, hasLength(16));
      expect(dates.first, '2026-03-05');
      expect(dates.last, '2026-03-20');
      expect(dates, contains('2026-03-08'));
      // No duplicates, no skips: every calendar day exactly once.
      expect(dates.toSet(), hasLength(16));
    });

    test('due enumeration contains the spring-forward day', () {
      final mar20 = DateTime(2026, 3, 20, 12);
      final due = hcDueDays(
          marks: const {}, type: 'restingHr', now: mar20, sweepDays: 16);
      expect(due, hasLength(16));
      expect(due, contains('2026-03-08'));
    });

    test('span counts calendar days across the spring-forward', () {
      final mar20 = DateTime(2026, 3, 20, 12);
      expect(
        hcDueSpanDays(
            dueDays: const ['2026-03-07', '2026-03-20'], now: mar20),
        14,
      );
    });

    test('markers are the ruled strings', () {
      expect(HcCoverageStore.storageKey, 'hc-coverage-v1');
      expect(HcPassDiagnostics.marker, 'HC_DUE_PASS');
    });
  });

  group('HcCoverageStore', () {
    HcCoverageStore storeOver(FakeDisk disk) {
      final store = HcCoverageStore.testInstance();
      store.debugSetStore(
          read: disk.read, write: disk.write, delete: disk.delete);
      return store;
    }

    final now = DateTime(2026, 12, 1, 12);

    test(
        'marks persist owner-bound and survive a re-warm for the '
        'same account', () async {
      final disk = FakeDisk();
      final store = storeOver(disk);
      await store.warmFromDisk(currentEmail: 'A@Example.com');
      await store.markRead(
        dates: const ['2026-11-30', '2026-12-01'],
        type: 'sleep',
        readAtMs: now.millisecondsSinceEpoch,
        now: now,
      );
      expect(disk.values[HcCoverageStore.storageKey], isNotNull);
      expect(disk.values[HcCoverageStore.storageKey], contains('"sleep"'));

      final warmed = storeOver(disk);
      await warmed.warmFromDisk(currentEmail: 'a@example.com');
      expect(warmed.markFor('2026-11-30', 'sleep'),
          now.millisecondsSinceEpoch);
      expect(warmed.markFor('2026-12-01', 'sleep'),
          now.millisecondsSinceEpoch);
      expect(warmed.markFor('2026-12-01', 'hrv'), isNull);
    });

    test('a different account drops the populated blob', () async {
      final disk = FakeDisk();
      final store = storeOver(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.markRead(
        dates: const ['2026-12-01'],
        type: 'sleep',
        readAtMs: now.millisecondsSinceEpoch,
        now: now,
      );

      final other = storeOver(disk);
      await other.warmFromDisk(currentEmail: 'b@example.com');
      expect(other.markFor('2026-12-01', 'sleep'), isNull);
      expect(other.ownerEmail, 'b@example.com');
    });

    test('a mark only moves forward', () async {
      final disk = FakeDisk();
      final store = storeOver(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.markRead(
        dates: const ['2026-11-20'],
        type: 'hrv',
        readAtMs: 2000,
        now: now,
      );
      await store.markRead(
        dates: const ['2026-11-20'],
        type: 'hrv',
        readAtMs: 1000, // an out-of-order earlier read
        now: now,
      );
      expect(store.markFor('2026-11-20', 'hrv'), 2000);
    });

    test('marks older than the widest window are pruned', () async {
      final disk = FakeDisk();
      final store = storeOver(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      // 2025-01-01 is far beyond the 400-day widest window
      // ending 2026-12-01 (floor 2025-10-28).
      await store.markRead(
        dates: const ['2025-01-01', '2026-12-01'],
        type: 'workouts',
        readAtMs: now.millisecondsSinceEpoch,
        now: now,
      );
      expect(store.markFor('2025-01-01', 'workouts'), isNull);
      expect(store.markFor('2026-12-01', 'workouts'),
          now.millisecondsSinceEpoch);
      expect(hcPruneFloor(now: now), '2025-10-28');
    });

    test(
        'pass diagnostics round-trip through the blob, counts '
        'only', () async {
      final disk = FakeDisk();
      final store = storeOver(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      const record = HcPassDiagnostics(atMs: 123456, perType: {
        'sleep': HcPassTypeCounts(due: 90, read: 0, failed: 90),
        'restingHr': HcPassTypeCounts(due: 2, read: 2, failed: 0),
      });
      await store.recordPass(record);

      final warmed = storeOver(disk);
      await warmed.warmFromDisk(currentEmail: 'a@example.com');
      expect(warmed.lastPass, isNotNull);
      expect(warmed.lastPass!.atMs, 123456);
      expect(warmed.lastPass!.perType['sleep']!.failed, 90);
      expect(warmed.lastPass!.perType['restingHr']!.read, 2);
      expect(HcPassDiagnostics.fromJson(record.toJson())!.perType['sleep'],
          const HcPassTypeCounts(due: 90, read: 0, failed: 90));
    });

    test(
        'pass diagnostics deferred count round-trips, and a '
        'pre-Rider-3 record without the field decodes as 0 '
        '(HEART RIDER 3, F3)', () async {
      const record = HcPassDiagnostics(atMs: 123457, perType: {
        'spikeSummary':
            HcPassTypeCounts(due: 24, read: 11, failed: 4, deferred: 9),
      });
      final roundTripped =
          HcPassDiagnostics.fromJson(record.toJson())!.perType['spikeSummary'];
      expect(
          roundTripped,
          const HcPassTypeCounts(
              due: 24, read: 11, failed: 4, deferred: 9));

      // A blob written before the deferred field existed.
      final legacy = HcPassDiagnostics.fromJson({
        'marker': 'HC_DUE_PASS',
        'atMs': 123458,
        'perType': {
          'spikeSummary': {'due': 24, 'read': 11, 'failed': 13},
        },
      })!;
      expect(legacy.perType['spikeSummary']!.deferred, 0);
      expect(legacy.perType['spikeSummary']!.failed, 13);
    });
  });

  group('stepped widening (Dec 23, 2026)', () {
    test('a leg with no backlog reads exactly its legacy window', () {
      expect(
          hcScopedWindowDays(
              legacyWindow: 31, dueSpan: 0, fullWindow: 180),
          31);
      expect(
          hcScopedWindowDays(
              legacyWindow: 31, dueSpan: 12, fullWindow: 180),
          31,
          reason: 'a span inside the window never narrows it');
    });

    test('a backlog widens by at most one step a pass, and works off', () {
      // The founder's device: calories due 180 days back, the same
      // 180-day read timing out on every pass, no day ever marked.
      expect(
          hcScopedWindowDays(
              legacyWindow: 31, dueSpan: 180, fullWindow: 180),
          61,
          reason: 'not the full 180 that had already proved too deep');

      // Each clean read marks what it covered, so the oldest due day
      // moves forward and the next pass reaches further back.
      var legacy = 31;
      var span = 180;
      final depths = <int>[];
      for (var pass = 0; pass < 6 && span > legacy; pass++) {
        final read = hcScopedWindowDays(
            legacyWindow: legacy, dueSpan: span, fullWindow: 180);
        depths.add(read);
        span = read >= span ? 0 : span - read;
      }
      expect(depths, [61, 61, 58],
          reason: 'the last pass only needs what is left');
      expect(span, 0, reason: 'the backlog is cleared, not stranded');
    });

    test('a first or backfill pass still reads its full window', () {
      // isFirst makes the legacy window the full cap; the step cap sits
      // above it, so the cap wins and nothing is clipped.
      expect(
          hcScopedWindowDays(
              legacyWindow: 180, dueSpan: 180, fullWindow: 180),
          180);
      expect(
          hcScopedWindowDays(
              legacyWindow: 90, dueSpan: 90, fullWindow: 90),
          90);
    });

    test('the step never pushes a read past the type full window', () {
      expect(
          hcScopedWindowDays(
              legacyWindow: 85, dueSpan: 90, fullWindow: 90),
          90);
    });
  });
}
