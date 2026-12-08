// patterns-surface package — data-layer tests for the outcome-tab
// rows, the hard-days lead card, the snapshot store and the
// refresher hook. Run under TZ=America/Denver.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/correlation_insight_store.dart';
import 'package:tabs_lab/src/data/correlation_refresh.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HabitDto;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/medications.dart';
import 'package:tabs_lab/src/data/pattern_surface.dart';
import 'package:tabs_lab/src/data/pattern_surface_copy.dart';
import 'package:tabs_lab/src/data/pattern_surface_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

// ── Fixture helpers ────────────────────────────────────────────────

const _start = '2026-09-01';
String _day(int i) => addDaysToDayKey(_start, i);

int _ts(String dayKey, {int hour = 12}) {
  final p = parseDayKey(dayKey)!;
  return DateTime(p.year, p.month, p.day, hour).millisecondsSinceEpoch;
}

QuickLogCategory _cat(String id, String name) => QuickLogCategory(
  id: id,
  name: name,
  icon: 'circle',
  colorHex: '#CCCCCC',
  isDefault: true,
  sortOrder: 0,
);

final _categories = [
  _cat('1', 'Symptoms'),
  _cat('6', 'Mood & Energy'),
  _cat('8', 'Medication'),
];

var _nextId = 0;

QuickLogEntry _feeling(String day, int v) => QuickLogEntry(
  id: 'f${_nextId++}',
  categoryId: '6',
  body: 'Feeling: $v/5',
  chips: '["Daily Ranking"]',
  manualText: '',
  timestamp: _ts(day),
);

QuickLogEntry _symptom(String day, String chip) => QuickLogEntry(
  id: 's${_nextId++}',
  categoryId: '1',
  body: chip,
  chips: jsonEncode([chip]),
  manualText: '',
  timestamp: _ts(day, hour: 15),
);

QuickLogEntry _dose(String day, String body) => QuickLogEntry(
  id: 'd${_nextId++}',
  categoryId: '8',
  body: body,
  chips: '[]',
  manualText: '',
  timestamp: _ts(day, hour: 9),
);

CorrelationInputs _inputs({
  Map<String, DailyBiometrics> bio = const {},
  List<QuickLogEntry> entries = const [],
  List<MedicationEntry> meds = const [],
}) => CorrelationInputs(
  biometrics: bio,
  entries: entries,
  categories: _categories,
  targetHistory: const [],
  medEvents: const [],
  medications: meds,
  nowDayKey: '2026-12-06',
);

Map<String, DailyBiometrics> _sleep(Map<int, int> minutesByOffset) => {
  for (final e in minutesByOffset.entries)
    _day(e.key): DailyBiometrics(date: _day(e.key), sleepMinutes: e.value),
};

PatternRow? _row(PatternSurfaceSnapshot s, PatternOutcome o, String id) {
  for (final r in s.rowsFor(o)) {
    if (r.factorId == id) return r;
  }
  return null;
}

/// Feeling on days 1..[days]; the first [shortDays] of them follow a
/// short (300-min) night, the rest a 480-min night.
PatternSurfaceSnapshot _sleepFeelingFixture({
  required int shortDays,
  required int days,
  List<int>? feelings,
}) {
  final entries = <QuickLogEntry>[
    for (var i = 1; i <= days; i++)
      _feeling(_day(i), feelings?[i - 1] ?? (i <= shortDays ? 2 : 4)),
  ];
  final bio = _sleep({
    for (var i = 0; i < days; i++) i: i < shortDays ? 300 : 480,
  });
  return computePatternSurface(
    _inputs(bio: bio, entries: entries),
    computedAtMs: 1,
  );
}

void main() {
  group('row math + day counts', () {
    test('feeling × short sleep: exact means and counts', () {
      final s = _sleepFeelingFixture(
        shortDays: 5,
        days: 14,
        feelings: [2, 2, 3, 2, 1, 4, 4, 3, 5, 4, 4, 3, 4, 5],
      );
      final r = _row(s, PatternOutcome.feeling, 'sleep_short')!;
      expect(r.nWith, 5);
      expect(r.nWithout, 9);
      expect(r.daysCompared, 14);
      expect(r.meanWith, 2.0);
      expect(r.meanWithout, 4.0);
      expect(
        patternRowSentence(PatternOutcome.feeling, r),
        'After nights under 6 hours of sleep, your feeling averaged 2.0 '
        'out of 5 vs 4.0 on other days.',
      );
      expect(patternRowDaysLine(r), '14 days compared · 5 with, 9 without');
      expect(s.schema, patternSurfaceSchema);
      expect(s.schema, 'patterns_surface_v1');
    });

    test('sleep tab: med factor, compact sleep, skipped dose is absent', () {
      final entries = <QuickLogEntry>[];
      final sleep = <int, int>{};
      for (var i = 1; i <= 14; i++) {
        entries.add(_feeling(_day(i), 3));
        if (i <= 6) entries.add(_dose(_day(i), 'Took Propranolol 10 mg'));
        if (i == 7) {
          entries.add(
            _dose(_day(i), '[Corrected to Skipped] Took Propranolol'),
          );
        }
        sleep[i] = i <= 6 ? 450 : 390; // 7h30m vs 6h30m
      }
      final s = computePatternSurface(
        _inputs(
          bio: _sleep(sleep),
          entries: entries,
          meds: [
            MedicationEntry(
              id: 'm1',
              name: 'Propranolol',
              startDate: 'Aug 1, 2026',
              dose: '10 mg',
              frequency: 'Daily',
            ),
          ],
        ),
        computedAtMs: 1,
      );
      final r = _row(s, PatternOutcome.sleep, 'med:Propranolol')!;
      expect(r.nWith, 6);
      expect(r.nWithout, 8); // day 7's skip counts as not taken
      expect(
        patternRowSentence(PatternOutcome.sleep, r),
        'On days you logged taking Propranolol, your sleep that night '
        'averaged 7h30m vs 6h30m on other days.',
      );
    });

    test('symptoms tab: incidence counts, never a percent', () {
      final entries = <QuickLogEntry>[];
      final bio = <String, DailyBiometrics>{};
      for (var i = 1; i <= 14; i++) {
        entries.add(_feeling(_day(i), 3));
        bio[_day(i)] = DailyBiometrics(
          date: _day(i),
          spikeCount: i <= 6 ? 2 : 0,
        );
        if (i <= 4 || i == 7) entries.add(_symptom(_day(i), 'Headache'));
      }
      final s = computePatternSurface(
        _inputs(bio: bio, entries: entries),
        computedAtMs: 1,
      );
      final r = _row(s, PatternOutcome.symptoms, 'spike_day')!;
      expect((r.xWith, r.nWith, r.xWithout, r.nWithout), (4, 6, 1, 8));
      final sentence = patternRowSentence(PatternOutcome.symptoms, r);
      expect(
        sentence,
        'On days with a heart-rate spike, symptoms were logged on 4 of 6 '
        'days vs 1 of 8 other days.',
      );
      expect(sentence.contains(correlationBannedCharacter), isFalse);
      // Outcome contamination: symptom chips never factor on Symptoms.
      expect(_row(s, PatternOutcome.symptoms, 'symptom:Headache'), isNull);
      // Spikes tab never carries the spike-day factor.
      expect(_row(s, PatternOutcome.spikes, 'spike_day'), isNull);
    });

    test('habit: days before its start are never counted', () {
      final entries = [for (var i = 1; i <= 24; i++) _feeling(_day(i), 3)];
      final habit = HabitDto(
        id: 'h1',
        title: 'Walk',
        logs: [for (var i = 5; i <= 12; i++) _day(i)],
        createdAt: DateTime(2026, 9, 6, 8), // day 5
      );
      final s = computePatternSurface(
        _inputs(entries: entries),
        habits: [habit],
        computedAtMs: 1,
      );
      final r = _row(s, PatternOutcome.feeling, 'habit:h1')!;
      expect(r.nWith, 8); // days 5..12
      expect(r.nWithout, 12); // days 13..24 — days 1..4 not assessable
    });
  });

  group('minimum-days threshold (meetsCorrelationFloor 5/5/14)', () {
    test('5 with + 9 without = 14 renders', () {
      final s = _sleepFeelingFixture(shortDays: 5, days: 14);
      expect(_row(s, PatternOutcome.feeling, 'sleep_short'), isNotNull);
    });

    test('4 with is suppressed entirely', () {
      final s = _sleepFeelingFixture(shortDays: 4, days: 18);
      expect(_row(s, PatternOutcome.feeling, 'sleep_short'), isNull);
    });

    test('5 with + 8 without = 13 total is suppressed', () {
      final s = _sleepFeelingFixture(shortDays: 5, days: 13);
      expect(_row(s, PatternOutcome.feeling, 'sleep_short'), isNull);
    });

    test('4 without is suppressed', () {
      final s = _sleepFeelingFixture(shortDays: 14, days: 18);
      expect(_row(s, PatternOutcome.feeling, 'sleep_short'), isNull);
    });
  });

  group('hard days lead card', () {
    // Days 1..16: hard days 1..6 (feeling 1–2), other days 7..16 (4).
    PatternSurfaceSnapshot hardFixture({int hardCount = 6}) {
      final entries = <QuickLogEntry>[];
      for (var i = 1; i <= 16; i++) {
        final hard = i <= hardCount;
        entries.add(_feeling(_day(i), hard ? (i.isEven ? 1 : 2) : 4));
        // B Headache: all hard days + 2 other days.
        if (hard || i == 7 || i == 8) {
          entries.add(_symptom(_day(i), 'Headache'));
        }
        // C Fatigue: every day (equal share → never "in common").
        entries.add(_symptom(_day(i), 'Fatigue'));
        // A flare: 5 of 6 hard days, 1 of 10 other days.
        if ((hard && i != 1) || i == 9) {
          entries.add(_symptom(_day(i), 'Flare Day'));
        }
        // E Nausea: 2 hard days only.
        if (i == 1 || i == 2) entries.add(_symptom(_day(i), 'Nausea'));
      }
      // sleep_short: no night before day 1; short before days 2..6,
      // long before days 7..16 → 5 of 5 hard, 0 of 10 other.
      final bio = _sleep({for (var i = 1; i <= 15; i++) i: i <= 5 ? 300 : 480});
      return computePatternSurface(
        _inputs(bio: bio, entries: entries),
        computedAtMs: 1,
      );
    }

    test('ranking: count desc, then share desc; top 3; equal share out', () {
      final card = hardFixture().hardDays;
      expect(card.meetsFloor, isTrue);
      expect(card.hardDays, 6);
      expect(card.otherDays, 10);
      expect(
        [for (final f in card.factors) f.factorId],
        ['symptom:Headache', 'sleep_short', 'flare'],
      );
      final b = card.factors.first;
      expect(
        (b.hardWith, b.hardAssessable, b.otherWith, b.otherAssessable),
        (6, 6, 2, 10),
      );
      final sleep = card.factors[1];
      expect((sleep.hardWith, sleep.hardAssessable), (5, 5));
      expect(
        patternHardDayFactorLine(sleep),
        '5 of 5 hard days came after under 6 hours of sleep',
      );
      expect(patternHardDayOtherLine(sleep), '0 of 10 other days');
      // Fatigue is on every day — not something hard days share.
      expect(card.factors.any((f) => f.factorId == 'symptom:Fatigue'), isFalse);
    });

    test('below the floor: no factors at all', () {
      final card = hardFixture(hardCount: 4).hardDays;
      expect(card.meetsFloor, isFalse);
      expect(card.factors, isEmpty);
      expect(card.hardDays, 4);
    });

    test('comparator is total and value-ordered', () {
      HardDayFactor f(String id, int hw, int ha) => HardDayFactor(
        factorId: id,
        kind: PatternFactorKind.symptom,
        name: id,
        hardWith: hw,
        hardAssessable: ha,
        otherWith: 0,
        otherAssessable: 10,
      );
      final list = [f('a', 3, 6), f('b', 5, 6), f('c', 5, 5), f('d', 5, 5)]
        ..sort(comparePatternHardDayFactors);
      expect([for (final x in list) x.factorId], ['c', 'd', 'b', 'a']);
    });
  });

  group('DST + founder-shaped fixture', () {
    test('fall-back week (Nov 1, 2026): every day counted exactly once', () {
      final entries = <QuickLogEntry>[];
      final bio = <String, DailyBiometrics>{};
      // Oct 25 .. Nov 8 (15 days); first 6 follow short nights.
      for (var i = 0; i < 15; i++) {
        final day = addDaysToDayKey('2026-10-25', i);
        entries.add(_feeling(day, i < 6 ? 2 : 4));
        final prev = addDaysToDayKey(day, -1);
        bio[prev] = DailyBiometrics(
          date: prev,
          sleepMinutes: i < 6 ? 300 : 480,
        );
      }
      final s = computePatternSurface(
        _inputs(bio: bio, entries: entries),
        computedAtMs: 1,
      );
      final r = _row(s, PatternOutcome.feeling, 'sleep_short')!;
      expect((r.nWith, r.nWithout), (6, 9));
      expect(s.throughDate, '2026-11-08');
    });

    test('90 gappy days: invariants, fixed order, JSON round-trip', () {
      final entries = <QuickLogEntry>[];
      final bio = <String, DailyBiometrics>{};
      const first = '2026-09-08';
      for (var i = 0; i < 90; i++) {
        final day = addDaysToDayKey(first, i);
        // ~1 in 5 days skips the check-in; feeling drifts with sleep.
        final sleepMin = (i % 9 == 0)
            ? null
            : (i % 4 == 0 ? 330 : 420 + i % 50);
        if (sleepMin != null || i % 13 == 0) {
          bio[day] = DailyBiometrics(
            date: day,
            sleepMinutes: sleepMin,
            spikeCount: i % 7 == 0 ? null : (i % 3 == 0 ? 2 : 0),
          );
        }
        if (i % 5 != 4) {
          entries.add(_feeling(day, i % 4 == 1 ? 2 : (i % 6 == 0 ? 1 : 4)));
        }
        if (i % 6 == 1) entries.add(_symptom(day, 'Dizziness'));
        if (i % 17 == 3) entries.add(_symptom(day, 'Flare Day'));
        if (i % 3 != 2) entries.add(_dose(day, 'Took Midodrine 5 mg'));
        if (i % 11 == 5) {
          entries.add(_dose(day, '[Corrected to Skipped] Took Midodrine'));
        }
      }
      final habits = [
        HabitDto(
          id: 'h-salt',
          title: 'Salt tabs',
          logs: [
            for (var i = 0; i < 90; i++)
              if (i % 2 == 0) addDaysToDayKey(first, i),
          ],
        ),
        HabitDto(id: 'h-new', title: 'Stretch', logs: const ['2026-12-01']),
      ];
      final s = computePatternSurface(
        _inputs(
          bio: bio,
          entries: entries,
          meds: [
            MedicationEntry(
              id: 'm',
              name: 'Midodrine',
              startDate: 'Jan 1, 2026',
              dose: '5 mg',
              frequency: 'Daily',
            ),
          ],
        ),
        habits: habits,
        computedAtMs: 42,
      );
      var anyRow = false;
      for (final o in PatternOutcome.values) {
        var lastKind = -1;
        for (final r in s.rowsFor(o)) {
          anyRow = true;
          expect(meetsCorrelationFloor(r.nWith, r.nWithout), isTrue);
          expect(r.daysCompared, lessThanOrEqualTo(90));
          expect(patternFactorAllowedFor(r.kind, o), isTrue);
          expect(r.kind.index, greaterThanOrEqualTo(lastKind));
          lastKind = r.kind.index;
          final sentence = patternRowSentence(o, r);
          expect(sentence.contains('%'), isFalse);
          for (final banned in correlationCopyBlocklist) {
            expect(sentence.contains(banned), isFalse);
          }
        }
      }
      expect(anyRow, isTrue);
      // A habit with one log can never clear the floor.
      expect(_row(s, PatternOutcome.feeling, 'habit:h-new'), isNull);
      final card = s.hardDays;
      expect(card.factors.length, lessThanOrEqualTo(3));
      for (var i = 1; i < card.factors.length; i++) {
        expect(
          comparePatternHardDayFactors(card.factors[i - 1], card.factors[i]),
          lessThan(0),
        );
      }
      final round = PatternSurfaceSnapshot.fromJson(
        jsonDecode(jsonEncode(s.toJson())),
      )!;
      expect(jsonEncode(round.toJson()), jsonEncode(s.toJson()));
    });

    test('foreign schema is dropped, not half-read', () {
      expect(PatternSurfaceSnapshot.fromJson({'schema': 'v0'}), isNull);
    });
  });

  group('PatternSurfaceStore', () {
    late Map<String, String> disk;
    PatternSurfaceStore store() {
      final s = PatternSurfaceStore.testInstance();
      s.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      return s;
    }

    final snap = _sleepFeelingFixture(shortDays: 5, days: 14);

    setUp(() => disk = {});

    test('round-trip through disk', () async {
      await store().write(snap);
      final read = await store().readOrThrow();
      expect(jsonEncode(read!.toJson()), jsonEncode(snap.toJson()));
    });

    test('a blob owned by another account is dropped', () async {
      final a = store();
      await a.warmFromDisk(currentEmail: 'a@example.com');
      await a.write(snap);
      final b = store();
      await b.warmFromDisk(currentEmail: 'b@example.com');
      expect(await b.read(), isNull);
      expect(disk.containsKey(PatternSurfaceStore.storageKey), isFalse);
    });

    test('corrupt blob: read is null, readOrThrow throws', () async {
      disk[PatternSurfaceStore.storageKey] = '{not json';
      final s = store();
      expect(await s.read(), isNull);
      expect(s.readOrThrow(), throwsStateError);
    });
  });

  group('refresher hook', () {
    setUp(TabsBackend.debugResetSharedCaches);

    Future<(PatternSurfaceStore, Map<String, String>)> run({
      required bool habitsFail,
      required bool pullFails,
      bool historyFails = false,
      PatternSurfaceSnapshot? seeded,
    }) async {
      final disk = <String, String>{};
      Future<String?> read(String k) async => disk[k];
      Future<void> write(String k, String v) async => disk[k] = v;
      Future<void> delete(String k) async => disk.remove(k);
      final surface = PatternSurfaceStore.testInstance()
        ..debugSetStore(read: read, write: write, delete: delete);
      if (seeded != null) await surface.write(seeded);
      final history = HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: historyFails
              ? (_) async => throw StateError('transient read failure')
              : read,
          write: write,
          delete: delete,
        );
      final insights = CorrelationInsightStore.testInstance()
        ..debugSetStore(read: read, write: write, delete: delete);
      final entries = [for (var i = 1; i <= 14; i++) _feeling(_day(i), 3)];
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path == '/api/habits') {
            return habitsFail
                ? http.Response('nope', 500)
                : http.Response(
                    jsonEncode({'success': true, 'habits': []}),
                    200,
                  );
          }
          if (request.url.path == '/api/sync/medication-events') {
            return http.Response(
              jsonEncode({'success': true, 'events': []}),
              200,
            );
          }
          if (pullFails) return http.Response('nope', 500);
          return http.Response(
            jsonEncode({
              'entries': [for (final e in entries) e.toSyncJson()],
              'categories': [for (final c in _categories) c.toSyncJson()],
              'profile': <String, dynamic>{},
            }),
            200,
          );
        }),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      await CorrelationRefresher(
        backend: backend,
        historyStore: history,
        insightStore: insights,
        medEventProvider: BackendMedChangeEventProvider(backend: backend),
        medListProvider: BackendMedicationListProvider(backend: backend),
        readEmail: () async => null,
        now: () => DateTime(2026, 9, 30, 12),
        surfaceStore: surface,
        habitsLoader: backend.fetchHabitsOrNull,
      ).refreshIfStale();
      return (surface, disk);
    }

    final seeded = PatternSurfaceSnapshot(
      windowStart: '2026-06-01',
      throughDate: '2026-08-29',
      computedAtMs: 7,
      rows: const {},
      hardDays: const HardDaysCard(
        meetsFloor: false,
        hardDays: 0,
        otherDays: 0,
      ),
    );

    test('success writes a fresh snapshot', () async {
      final (surface, _) = await run(habitsFail: false, pullFails: false);
      final s = await surface.read();
      expect(s, isNotNull);
      expect(s!.throughDate, _day(14));
      expect(s.computedAtMs, DateTime(2026, 9, 30, 12).millisecondsSinceEpoch);
    });

    test('failed habits load never overwrites the stored snapshot', () async {
      final (surface, _) = await run(
        habitsFail: true,
        pullFails: false,
        seeded: seeded,
      );
      expect((await surface.read())!.computedAtMs, 7);
    });

    test('failed biometrics read never overwrites the stored snapshot '
        '(pre-check finding 1)', () async {
      final (surface, _) = await run(
        habitsFail: false,
        pullFails: false,
        historyFails: true,
        seeded: seeded,
      );
      expect((await surface.read())!.computedAtMs, 7);
    });

    test('failed entries pull never overwrites the stored snapshot', () async {
      final (surface, _) = await run(
        habitsFail: false,
        pullFails: true,
        seeded: seeded,
      );
      expect((await surface.read())!.computedAtMs, 7);
    });
  });
}
