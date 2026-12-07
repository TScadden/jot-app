import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/sleep_need.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';

import 'sleep_need_v2_frozen_pull.dart';

/// Sleep Need Estimator v2 — ACCEPTANCE Part II fail-first
/// contract (~/workspace/build-sleep-need-v2/ACCEPTANCE.md).
/// Every test here fails on the R70 code path (no tiers, no
/// ledgers, no guard, no veto exist there) or on a naive v2, as
/// noted per test; the naive-variant failures were verified by
/// mutation during the build and are recorded in the package
/// STAGE-LOG.

String _key(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Consecutive nights starting [start], TST from [tstFor] (index
/// 0-based), with optional per-index overrides.
List<SleepNeedV2Night> _series(
  DateTime start,
  int count,
  int Function(int i) tstFor, {
  Map<int, SleepNeedV2Night Function(String date, int tst)> overrides =
      const {},
}) {
  return [
    for (var i = 0; i < count; i++)
      overrides.containsKey(i)
          ? overrides[i]!(_key(start.add(Duration(days: i))), tstFor(i))
          : SleepNeedV2Night(
              date: _key(start.add(Duration(days: i))),
              tstMinutes: tstFor(i),
            ),
  ];
}

final _start = DateTime(2026, 1, 5); // a Monday

void main() {
  group('Baseline tiers', () {
    test('T1: satiation fixture recovers the plateau, rebound '
        'nights 1-2 excluded from the pool', () {
      // 20 ordinary nights at 480, then 3 runs of 3 alarm-free
      // nights (540 rebound, 510 rebound, 480 plateau) separated
      // by ordinary nights. Pool (nights 3+ of runs) = 3 x 480.
      // A naive build pooling nights 1-2 reads a median of 510
      // and misses the +/-15 bar.
      final nights = <SleepNeedV2Night>[];
      var day = 0;
      void add(int tst,
          {bool alarm = false, int? tib, double? eff}) {
        nights.add(SleepNeedV2Night(
          date: _key(_start.add(Duration(days: day++))),
          tstMinutes: tst,
          alarmFree: alarm,
          timeInBedMinutes: tib,
          efficiency: eff,
        ));
      }

      for (var i = 0; i < 20; i++) {
        add(480);
      }
      for (var run = 0; run < 3; run++) {
        add(540, alarm: true, tib: 660, eff: 0.86);
        add(510, alarm: true, tib: 660, eff: 0.86);
        add(480, alarm: true, tib: 660, eff: 0.86);
        if (run < 2) add(480);
      }
      add(480); // a final ordinary night so the last raw sees the full pool
      final replay = replaySleepNeedV2(nights, priorMinutes: 495);
      final lastRaw = replay.nights.last.rawTargetMinutes!;
      expect(lastRaw, closeTo(480, 15),
          reason: 'combined estimate must recover the satiation '
              'plateau within 15 min');
      // Pool of 3 qualifying nights < 7 => NOT calibrated.
      expect(replay.nights.last.calibrated, isFalse);
      expect(replay.nights.last.halfRangeMinutes, 60);
    });

    test('T1b: >=7 pool nights across >=2 runs calibrates', () {
      final nights = <SleepNeedV2Night>[];
      var day = 0;
      void add(int tst, {bool alarm = false}) {
        nights.add(SleepNeedV2Night(
          date: _key(_start.add(Duration(days: day++))),
          tstMinutes: tst,
          alarmFree: alarm,
          timeInBedMinutes: alarm ? 660 : null,
          efficiency: alarm ? 0.86 : null,
        ));
      }

      for (var i = 0; i < 20; i++) {
        add(480);
      }
      for (var run = 0; run < 2; run++) {
        add(540, alarm: true);
        add(510, alarm: true);
        for (var k = 0; k < 4; k++) {
          add(480, alarm: true);
        }
        if (run == 0) add(480);
      }
      add(480);
      final replay = replaySleepNeedV2(nights, priorMinutes: 495);
      expect(replay.nights.last.calibrated, isTrue);
      expect(replay.nights.last.halfRangeMinutes, 30);
    });

    test('T2: Tier 2 dark — populated proxy fields change '
        'nothing bit-for-bit', () {
      // HRV/RHR populated with an inverting pattern (the Daily
      // Score trap shape) but no >1SD excursions, so the §6 veto
      // never fires; Tier 2 has no input, so outputs must be
      // identical to the null-field replay on every row.
      List<SleepNeedV2Night> build(bool withProxies) => _series(
            _start,
            40,
            (i) => 500,
            overrides: withProxies
                ? {
                    for (var i = 0; i < 40; i++)
                      i: (date, tst) => SleepNeedV2Night(
                            date: date,
                            tstMinutes: tst,
                            hrvMs: i.isEven ? 59.0 : 61.0,
                            restingHrBpm: i.isEven ? 60 : 62,
                          ),
                  }
                : const {},
          );
      final a = replaySleepNeedV2(build(false), priorMinutes: 495);
      final b = replaySleepNeedV2(build(true), priorMinutes: 495);
      for (var i = 0; i < 40; i++) {
        expect(b.nights[i].baselineMinutes, a.nights[i].baselineMinutes);
        expect(b.nights[i].tonightNeedMinutes, a.nights[i].tonightNeedMinutes);
        expect(b.nights[i].debtSlowMinutes, a.nights[i].debtSlowMinutes);
      }
    });

    test('T3: circularity escape + prior floor clause', () {
      // Fixture A (ACCEPTANCE T3): true need ~510, alarm-capped
      // 390 weekdays / 540 free days (5:2). v2 must print a
      // provisional N above the weekday cap.
      final a = replaySleepNeedV2(
        _series(_start, 100, (i) => i % 7 < 5 ? 390 : 540),
        priorMinutes: 480,
      );
      expect(a.current.baselineMinutes, greaterThan(390));
      expect(a.current.baselineMinutes, greaterThanOrEqualTo(480));
      expect(a.nights.last.calibrated, isFalse); // provisional

      // Fixture B (VERA condition 4): chronic-restriction history
      // whose P90 sits BELOW the age prior (all nights <= 420).
      // A naive build without the Tier-3 prior floor prints
      // ~438; the real build must not print below the prior.
      final b = replaySleepNeedV2(
        _series(_start, 100, (i) => 400),
        priorMinutes: 480,
      );
      expect(b.current.baselineMinutes, closeTo(480, 0.5));
      expect(b.current.baselineMinutes, greaterThan(470));
    });

    test('T4: bounds — the combination is clamped to [390, 630] '
        'and the prior floor holds on a short history', () {
      // Long-sleep history: the unclamped combination exceeds
      // 630 (computed naively here: tier weight .25 on a 700
      // P90, prior weight 30/330 on 480) — a naive unbounded
      // build prints ~641; the real build must print 630.
      final naive = (0.25 * 700 + (30 / 330) * 480) / (0.25 + 30 / 330);
      expect(naive, greaterThan(630));
      final hi = replaySleepNeedV2(
        _series(_start, 300, (i) => 700),
        priorMinutes: 480,
      );
      expect(hi.current.baselineMinutes, closeTo(630, 0.01));
      // Short history: every ingredient is floored by the prior
      // inside Tier 3, so the displayed N is the prior itself
      // and can never approach the sub-420 region (see the
      // STAGE-LOG note on the floor's reachability).
      final lo = replaySleepNeedV2(
        _series(_start, 300, (i) => 300),
        priorMinutes: 450,
      );
      expect(lo.current.baselineMinutes, closeTo(450, 0.01));
      expect(lo.current.baselineMinutes,
          greaterThanOrEqualTo(sleepNeedFloorMinutes));
    });

    test('T5: weekly adaptation cap + tagged-week freeze', () {
      // Step change at night 61: raw jumps; displayed N may move
      // at most 10 min per 7 days.
      final stepped = replaySleepNeedV2(
        _series(_start, 120, (i) => i < 60 ? 450 : 650),
        priorMinutes: 480,
      );
      double? prev;
      var lastMoveDay = -100;
      for (var i = 0; i < stepped.nights.length; i++) {
        final n = stepped.nights[i].baselineMinutes;
        if (n != null && prev != null && n != prev) {
          expect((n - prev).abs(), lessThanOrEqualTo(10.01));
          expect(i - lastMoveDay, greaterThanOrEqualTo(7 - 1),
              reason: 'baseline moves at most weekly');
          if ((n - prev).abs() > 0.001) lastMoveDay = i;
        }
        if (n != null) prev = n;
      }
      // Tagged week: 7 illness nights at 200 inserted mid-series
      // move the baseline by 0 and contribute no nights — the
      // first post-tag raw equals the no-tag control's raw on
      // the same date offset.
      List<SleepNeedV2Night> withTags(bool tags) => _series(
            _start,
            60,
            (i) => 500,
            overrides: tags
                ? {
                    for (var i = 30; i < 37; i++)
                      i: (date, tst) => SleepNeedV2Night(
                            date: date,
                            tstMinutes: 200,
                            tagged: true,
                          ),
                  }
                : const {},
          );
      final tagged = replaySleepNeedV2(withTags(true), priorMinutes: 480);
      final control = replaySleepNeedV2(withTags(false), priorMinutes: 480);
      expect(tagged.nights[36].baselineMinutes,
          tagged.nights[29].baselineMinutes,
          reason: 'a tagged week moves the displayed baseline by 0');
      expect(tagged.nights[37].rawTargetMinutes,
          control.nights[37].rawTargetMinutes,
          reason: 'tagged nights contribute to no tier window');
      expect(tagged.nights[36].debtSlowMinutes,
          tagged.nights[29].debtSlowMinutes,
          reason: 'tagged nights do not move the ledgers');
    });

    test('T6: research §6.4 worked contrast — v2 does not '
        'pronounce the chronic user nearly fine', () {
      // Chronic user: need ~510, sleeps 390 weekdays / 540
      // weekends (5:2), 120 nights.
      final nights = _series(_start, 120, (i) => i % 7 < 5 ? 390 : 540);
      final v2 = replaySleepNeedV2(nights, priorMinutes: 480);
      expect(v2.current.baselineMinutes, greaterThanOrEqualTo(480));
      expect(v2.current.debtSlowMinutes, greaterThan(180),
          reason: 'D_slow must settle multi-hour, not roll off');
      // The R70 contrast on the same fixture: its debt term is
      // the capped 7-night sum (<= 120) — R70 cannot express a
      // multi-hour persistent debt at all.
      final map = {for (final n in nights) n.date: n.tstMinutes};
      final r70 = estimateSleepNeed(map)!;
      expect(r70.tonightNeedMinutes - r70.baseNeedMinutes,
          lessThanOrEqualTo(sleepNeedDebtCapMinutes));
    });
  });

  group('Debt ledgers', () {
    test('D1: ledger arithmetic reproduces the hand-computed '
        'sequence to the minute', () {
      // 14 nights at 600 (history), then nights at 400.
      // First display at index 14: raw = (0.25*600 + (30/44)*480)
      //   / (0.25 + 30/44) = 512.20; dispN = 512.20.
      // Night 15 (idx 14): sf = 112.20 -> fast 112.20, slow 112.20.
      // Night 16: tonight = 512.20 + 0.33*112.20 = 549.23;
      //   fast = .35*112.20+112.20 = 151.47;
      //   slow = .90*112.20+112.20 = 213.18.
      // Night 17: tonight = 512.20 + .33*213.18 = 582.55;
      //   fast = 165.21; slow = 304.06.
      final nights = _series(_start, 17, (i) => i < 14 ? 600 : 400);
      final r = replaySleepNeedV2(nights, priorMinutes: 480);
      expect(r.nights[13].baselineMinutes, isNull,
          reason: 'no display before 14 nights of history');
      expect(r.nights[14].baselineMinutes, closeTo(512.20, 0.05));
      expect(r.nights[14].debtFastMinutes, closeTo(112.20, 0.05));
      expect(r.nights[14].debtSlowMinutes, closeTo(112.20, 0.05));
      expect(r.nights[15].tonightNeedMinutes, closeTo(549.23, 0.05));
      expect(r.nights[15].debtFastMinutes, closeTo(151.47, 0.05));
      expect(r.nights[15].debtSlowMinutes, closeTo(213.18, 0.05));
      expect(r.nights[16].tonightNeedMinutes, closeTo(582.55, 0.05));
      expect(r.nights[16].debtSlowMinutes, closeTo(304.06, 0.05));
    });

    test('D2: internal clamp 1800 — a chronic history drives '
        'D_slow past 600 without pinning', () {
      final nights = _series(_start, 74, (i) => i < 14 ? 480 : 300);
      final r = replaySleepNeedV2(nights, priorMinutes: 480);
      expect(r.current.debtSlowMinutes, greaterThan(600),
          reason: 'a naive 600-clamp build pins here and fails');
      expect(r.current.debtSlowMinutes,
          lessThanOrEqualTo(sleepNeedLedgerClampMinutes));
    });

    test('D3: outlier guard excludes a two-source disagreement '
        'from ledgers and tiers, counted in provenance', () {
      // 14 nights at 400 pin the baseline at the 480 prior;
      // night idx 14 (also 400) banks 80 min of slow debt.
      // Night idx 15: primary 700 vs alt 400 (>60 apart).
      List<SleepNeedV2Night> build(int? alt, {bool omit = false}) => [
            for (var i = 0; i < 17; i++)
              if (!(omit && i == 15))
                SleepNeedV2Night(
                  date: _key(_start.add(Duration(days: i))),
                  tstMinutes: i == 15 ? 700 : 400,
                  altTstMinutes: i == 15 ? alt : null,
                ),
          ];
      final excluded = replaySleepNeedV2(build(400), priorMinutes: 480);
      final counted = replaySleepNeedV2(build(700), priorMinutes: 480);
      final absent = replaySleepNeedV2(build(null, omit: true),
          priorMinutes: 480);
      expect(excluded.nights[14].debtSlowMinutes, closeTo(80, 1e-9));
      expect(excluded.nights[15].excluded, isTrue);
      expect(excluded.nights[15].exclusionBranch, 'sourceMismatch');
      expect(excluded.nights[15].excludedNightsSoFar, 1);
      expect(counted.nights[15].excluded, isFalse);
      // Ledger skip: the excluded night moves neither ledger
      // (no accrual, no credit, no decay); the counted night's
      // 220-min surplus pays the debt off.
      expect(excluded.nights[15].debtSlowMinutes, closeTo(80, 1e-9));
      expect(counted.nights[15].debtSlowMinutes, closeTo(0, 1e-9));
      // Tier exclusion: the row after the excluded night reads
      // exactly as if the night were absent from the history.
      final absentRow16 =
          absent.nights.firstWhere((x) => x.date == excluded.nights[16].date);
      expect(excluded.nights[16].rawTargetMinutes,
          absentRow16.rawTargetMinutes);
    });

    test('D4: surplus credit order — a +120 night reduces '
        'D_slow by exactly 72 after decay; nap surplus credits '
        'D_fast in full', () {
      // All-480 history pins N at exactly 480.
      // Night A (idx 14): TST 380 -> sf 100 -> slow 100, fast 100.
      // Night B (idx 15): TST 600 -> surplus 120 -> credit 72 ->
      //   slow = 0.9*100 - 72 = 18; fast = 0.35*100 - 72 -> 0.
      final plain = _series(_start, 16, (i) => i == 14 ? 380 : (i == 15 ? 600 : 480));
      final r = replaySleepNeedV2(plain, priorMinutes: 480);
      expect(r.nights[14].debtSlowMinutes, closeTo(100, 1e-9));
      expect(r.nights[15].debtSlowMinutes, closeTo(18, 1e-9));
      expect(r.nights[15].debtFastMinutes, closeTo(0, 1e-9));

      // Nap variant: three short nights (cycle 245 — above the
      // outlier guard's half-median line) build fast 346.04 /
      // slow 636.85; then a night whose +120 surplus arrives
      // via yesterday's nap (store TST 480 + nap(D-1) 120,
      // nap(D) 0 -> cycle 600): D_fast credits the nap portion
      // in FULL: fast = 0.35*346.04 - 120 = 1.11 (a 0.6 credit
      // would give 49.11); slow = 0.9*636.85 - 72 = 501.17.
      // The last short night's store TST is 365: 120 of it is
      // that day's own nap, which belongs to the NEXT night's
      // cycle, leaving a 245 cycle TST.
      final napNights = _series(
        _start,
        18,
        (i) => (i == 14 || i == 15) ? 245 : (i == 16 ? 365 : 480),
        overrides: {
          16: (date, tst) => SleepNeedV2Night(
                date: date,
                tstMinutes: tst,
                napMinutes: 120, // nap ON day 16 credits night 17
              ),
        },
      );
      final rn = replaySleepNeedV2(napNights, priorMinutes: 480);
      expect(rn.nights[16].debtFastMinutes, closeTo(346.04, 0.01));
      expect(rn.nights[16].debtSlowMinutes, closeTo(636.85, 0.01));
      expect(rn.nights[17].debtFastMinutes, closeTo(1.11, 0.01));
      expect(rn.nights[17].debtSlowMinutes, closeTo(501.17, 0.01));
    });

    test('D5: outlier re-entry — corrected sources re-enter; '
        'uncorrected stay excluded; earlier rows never change', () {
      List<SleepNeedV2Night> build(int alt) => _series(
            _start,
            30,
            (i) => i == 20 ? 300 : 480,
            overrides: {
              20: (date, tst) => SleepNeedV2Night(
                    date: date,
                    tstMinutes: tst,
                    altTstMinutes: alt,
                  ),
            },
          );
      final stuck = replaySleepNeedV2(build(500), priorMinutes: 480);
      final healed = replaySleepNeedV2(build(320), priorMinutes: 480);
      expect(stuck.nights[20].excluded, isTrue);
      expect(healed.nights[20].excluded, isFalse);
      // Rows before the corrected night are bit-for-bit identical
      // in both replays (corrections flow forward only), and the
      // corrected night's own baseline — computed from prior
      // nights — is identical too.
      for (var i = 0; i <= 20; i++) {
        expect(healed.nights[i].baselineMinutes,
            stuck.nights[i].baselineMinutes);
      }
      // From the corrected night onward the ledgers include it:
      // its 180-min shortfall lands in the healed replay only.
      expect(healed.nights[20].debtSlowMinutes,
          greaterThan(stuck.nights[20].debtSlowMinutes));
    });
  });

  group('TonightNeed + display state', () {
    test('N1: cap +90 total above baseline; no-nap target never '
        'below baseline; nap credit floors at 390', () {
      // Cap: chronic debt saturates the spread.
      final chronic = replaySleepNeedV2(
        _series(_start, 60, (i) => i < 14 ? 480 : 300),
        priorMinutes: 480,
      );
      final last = chronic.nights.last;
      expect(last.tonightNeedMinutes! - last.baselineMinutes!,
          closeTo(90, 0.01));
      // No-nap floor: a debt-free flat history — tonight == N on
      // every displayed row (never below baseline).
      final flat = replaySleepNeedV2(
        _series(_start, 30, (i) => 480),
        priorMinutes: 480,
      );
      for (final row in flat.nights) {
        if (row.tonightNeedMinutes != null) {
          expect(row.tonightNeedMinutes,
              greaterThanOrEqualTo(row.baselineMinutes! - 1e-9));
        }
      }
      // Nap floor: a 300-min nap today against a 480 baseline
      // with no debt would give 180 — the target floors at 390,
      // and the late-nap banner flag rides along.
      final napped = replaySleepNeedV2(
        _series(_start, 30, (i) => 480),
        priorMinutes: 480,
        todayNapMinutes: 300,
        todayNapEndsLate: true,
      );
      expect(napped.current.tonightNeedMinutes, closeTo(390, 0.01));
      expect(napped.current.lateNapToday, isTrue);
    });

    test('N2: cap-binding streak counts consecutive capped '
        'nights (the AMENDMENT D disclosure trigger)', () {
      final chronic = replaySleepNeedV2(
        _series(_start, 90, (i) => i < 14 ? 480 : 300),
        priorMinutes: 480,
      );
      // Find a run where the streak passes 6 then 7 on
      // consecutive rows.
      var sawSixThenSeven = false;
      for (var i = 1; i < chronic.nights.length; i++) {
        if (chronic.nights[i - 1].capBindingStreak == 6 &&
            chronic.nights[i].capBindingStreak == 7) {
          sawSixThenSeven = true;
        }
      }
      expect(sawSixThenSeven, isTrue,
          reason: 'the disclosure needs a clean 6 -> 7 boundary');
      expect(chronic.current.capBindingStreak, greaterThanOrEqualTo(7));
    });

    test('N4: HRV veto — two off-baseline mornings at target '
        'hold debt-cleared false and exclude the nights from '
        'Tier 3', () {
      // 17 nights at 500 (HRV alternating 58/62: mean 60, SD 2),
      // then 2 mornings with HRV 40 (>1 SD below) on 700-min
      // nights that met their target. If those 700s entered the
      // Tier-3 window, the next raw would rise (P90 540-based);
      // excluded, it stays 500-based.
      final nights = _series(
        _start,
        20,
        (i) => i >= 17 ? 700 : 500,
        overrides: {
          for (var i = 0; i < 20; i++)
            i: (date, tst) => SleepNeedV2Night(
                  date: date,
                  tstMinutes: tst,
                  hrvMs: i >= 17 ? 40.0 : (i.isEven ? 58.0 : 62.0),
                ),
        },
      );
      final r = replaySleepNeedV2(nights, priorMinutes: 480);
      expect(r.nights[18].vetoActive, isTrue,
          reason: 'the second off-baseline morning completes the veto');
      expect(r.nights[18].debtCleared, isFalse);
      // Row 19's raw is computed from a window excluding both
      // crash nights: P90 of the seventeen 500s = 500, so raw =
      // (0.25*500 + (30/49)*480) / (0.25 + 30/49).
      final expected = (0.25 * 500 + (30 / 49) * 480) / (0.25 + 30 / 49);
      expect(r.nights[19].rawTargetMinutes, closeTo(expected, 0.05));
    });
  });

  group('Snapshot parity (S2)', () {
    test('S2: the built estimator reproduces the build-harness '
        'outputs on the frozen pull', () {
      final nights = <SleepNeedV2Night>[];
      for (final line in sleepNeedV2FrozenPullCsv.trim().split('\n')) {
        final f = line.split(',');
        nights.add(SleepNeedV2Night(
          date: f[0],
          tstMinutes: int.parse(f[1]),
          altTstMinutes: f[2].isEmpty ? null : int.parse(f[2]),
          hrvMs: f[3].isEmpty ? null : double.parse(f[3]),
          restingHrBpm: f[4].isEmpty ? null : int.parse(f[4]),
        ));
      }
      expect(nights.length, 118);
      final r = replaySleepNeedV2(nights, priorMinutes: 495);
      SleepNeedV2NightResult row(String date) =>
          r.nights.firstWhere((x) => x.date == date);

      // First display: 14 nights of history (row index 14).
      expect(row('2026-08-21').baselineMinutes, isNull);
      expect(row('2026-08-22').baselineMinutes, isNotNull);

      // Probe rows from scripts/build_harness.py (the pinned
      // build definitions; BACKTEST §4's 539/629 were the
      // design-harness definitions — see the STAGE-LOG parity
      // note for the +4/+4 definition delta).
      void probe(String date, double n, double tonight) {
        expect(row(date).baselineMinutes, closeTo(n, 0.6),
            reason: '$date baseline');
        expect(row(date).tonightNeedMinutes, closeTo(tonight, 0.6),
            reason: '$date tonight');
      }

      probe('2026-09-01', 503.05, 579.59);
      probe('2026-10-01', 516.04, 606.04);
      probe('2026-11-01', 528.17, 618.17);
      probe('2026-12-04', 542.81, 632.81);
      probe('2026-12-05', 542.81, 632.81);
      final dec5 = row('2026-12-05');
      expect(dec5.baselineMinutes!.round(), 543);
      expect(dec5.tonightNeedMinutes!.round(), 633);
      expect(dec5.debtSlowMinutes, closeTo(1181.5, 1.0));
      expect(dec5.debtFastMinutes, closeTo(296.4, 1.0));
      expect(row('2026-12-04').debtSlowMinutes, closeTo(1063.0, 1.0));

      // Outlier guard on the real pull: the three convicted
      // nights, with their branches.
      expect(row('2026-11-22').excluded, isTrue);
      expect(row('2026-11-22').exclusionBranch, 'sourceMismatch');
      expect(row('2026-11-28').excluded, isTrue);
      expect(row('2026-11-28').exclusionBranch, 'partialNight');
      expect(row('2026-12-01').excluded, isTrue);
      expect(row('2026-12-01').exclusionBranch, 'sourceMismatch');
      expect(dec5.excludedNightsSoFar, 3);
      // The veto never fires on the founder's pull.
      expect(r.nights.every((x) => !x.vetoActive), isTrue);
    });
  });
}
