import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';

/// Workout dedup (Dec 8, 2026) — the pure pieces: the type
/// gate, the strict window overlap, and the combined display
/// line. The founder's shape is pinned literally: the Tabs
/// side contributes "15 push-ups · 3 sets", Health Connect
/// contributes the duration — "15 push-ups · 3 sets · 20 min"
/// for a 20-minute HC window — and the reps/sets segments are
/// byte-identical to the segments Push-Up View itself writes
/// into the stored body (composed from existing strings, no
/// new copy).

const t0 = 1796600000000;

QuickLogEntry _pu({
  int reps = 15,
  List<int> sets = const [5, 5, 5],
  int seconds = 400,
  PushUpSessionMode mode = PushUpSessionMode.camera,
  int startMs = t0,
}) =>
    buildPushUpSessionEntry(
      id: 'pu1',
      categoryId: '5',
      payload: PushUpSessionPayload(
        reps: reps,
        sets: sets,
        seconds: seconds,
        mode: mode,
      ),
      timestampMs: startMs,
    );

WorkoutLink _factsLink(int startMs, int endMs, {String entryId = 'pu1'}) =>
    WorkoutLink(
      state: WorkoutLinkState.adopted,
      entryId: entryId,
      origin: WorkoutLinkOrigin.manual,
      sessionStartMs: startMs,
      sessionEndMs: endMs,
      exerciseType: 70,
    );

void main() {
  group('type gate', () {
    test('the plausible recognitions merge', () {
      for (final t in [0, 13, 70, 81]) {
        expect(pushUpMergeTypeCompatible(t), isTrue, reason: 'type $t');
      }
    });

    test('every other workout kind never merges', () {
      // Walking, Running, Cycling — plus a spread of others.
      for (final t in [79, 56, 8, 1, 31, 44, 82, 100]) {
        expect(pushUpMergeTypeCompatible(t), isFalse, reason: 'type $t');
      }
    });
  });

  group('window overlap — strict', () {
    test('containment both ways overlaps', () {
      expect(pushUpWindowsOverlap(0, 100, 20, 80), isTrue);
      expect(pushUpWindowsOverlap(20, 80, 0, 100), isTrue);
    });

    test('partial overlap both directions', () {
      expect(pushUpWindowsOverlap(0, 100, 50, 150), isTrue);
      expect(pushUpWindowsOverlap(50, 150, 0, 100), isTrue);
    });

    test('endpoint-touching does NOT overlap (back-to-back)', () {
      expect(pushUpWindowsOverlap(0, 100, 100, 200), isFalse);
      expect(pushUpWindowsOverlap(100, 200, 0, 100), isFalse);
    });

    test('disjoint windows do not overlap', () {
      expect(pushUpWindowsOverlap(0, 100, 200, 300), isFalse);
    });
  });

  group('entry window', () {
    test('timestamp + payload seconds', () {
      final w = pushUpEntryWindow(_pu());
      expect(w, isNotNull);
      expect(w!.startMs, t0);
      expect(w.endMs, t0 + 400000);
    });

    test('null for a non-Push-Up entry', () {
      const plain = QuickLogEntry(
        id: 'x',
        categoryId: '7',
        body: 'note',
        chips: '[]',
        manualText: '',
        timestamp: t0,
      );
      expect(pushUpEntryWindow(plain), isNull);
    });
  });

  group('combined body — the founder shape', () {
    test('15 push-ups · 3 sets · 20 min from a 20-minute HC window',
        () {
      // HC window: starts 2 min before the phone session, ends
      // 18 min after it starts → 20 minutes wall clock.
      final body = mergedPushUpBody(_pu(), [_factsLink(t0 - 120000, t0 + 1080000)]);
      expect(body, '15 push-ups · 3 sets · 20 min');
    });

    test('reps/sets segments are byte-identical to savedEntryBody',
        () {
      final stored = PushUpViewStrings.savedEntryBody(
        reps: 15,
        setCount: 3,
        seconds: 400,
        tapMode: false,
      );
      final merged =
          mergedPushUpBody(_pu(), [_factsLink(t0 - 120000, t0 + 1080000)])!;
      final storedParts = stored.split(' · ');
      final mergedParts = merged.split(' · ');
      expect(mergedParts[0], storedParts[0]);
      expect(mergedParts[1], storedParts[1]);
      // The third segment differs by design: the HC duration
      // replaces the Tabs timer duration in the display only.
      expect(storedParts[2], '6:40');
      expect(mergedParts[2], '20 min');
    });

    test('tap mode keeps its ruled suffix', () {
      final body = mergedPushUpBody(
        _pu(mode: PushUpSessionMode.tap),
        [_factsLink(t0 - 120000, t0 + 1080000)],
      );
      expect(body, '15 push-ups · 3 sets · 20 min · Tap mode');
    });

    test('singulars: 1 push-up · 1 set', () {
      final body = mergedPushUpBody(
        _pu(reps: 1, sets: const [1]),
        [_factsLink(t0 - 120000, t0 + 1080000)],
      );
      expect(body, '1 push-up · 1 set · 20 min');
    });

    test('split session: the duration spans the union window', () {
      // Two adopted sessions for the same workout: the union
      // runs from the first start to the last end (20 min),
      // not either session alone (11 min / 10.67 min).
      final body = mergedPushUpBody(_pu(), [
        _factsLink(t0 - 60000, t0 + 600000),
        _factsLink(t0 + 500000, t0 + 1140000),
      ]);
      expect(body, '15 push-ups · 3 sets · 20 min');
    });

    test('minutes round like the synced entries do', () {
      // 20 min 10 s → 20 min.
      final body = mergedPushUpBody(_pu(), [_factsLink(t0, t0 + 1210000)]);
      expect(body, endsWith('· 20 min'));
    });
  });

  group('combined body — null cases (entry renders as stored)', () {
    test('no links at all', () {
      expect(mergedPushUpBody(_pu(), const []), isNull);
    });

    test('a link without session facts composes nothing', () {
      const bare = WorkoutLink(
        state: WorkoutLinkState.adopted,
        entryId: 'pu1',
        origin: WorkoutLinkOrigin.manual,
      );
      expect(mergedPushUpBody(_pu(), [bare]), isNull);
    });

    test('a tombstoned link composes nothing', () {
      final dead = WorkoutLink(
        state: WorkoutLinkState.tombstoned,
        entryId: 'pu1',
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: t0 - 120000,
        sessionEndMs: t0 + 1080000,
      );
      expect(mergedPushUpBody(_pu(), [dead]), isNull);
    });

    test('a facts link for a DIFFERENT entry is not consulted '
        'by the composer contract — links are pre-filtered by '
        'linksForEntry; a facts-bearing live link composes', () {
      // mergedPushUpBody trusts the caller's link list (the
      // store's linksForEntry is the filter); this pins that
      // the composer itself needs only facts + liveness.
      final body = mergedPushUpBody(_pu(), [_factsLink(t0, t0 + 1200000)]);
      expect(body, '15 push-ups · 3 sets · 20 min');
    });

    test('a sub-minute HC window composes nothing', () {
      expect(mergedPushUpBody(_pu(), [_factsLink(t0, t0 + 29000)]), isNull);
    });

    test('a non-Push-Up entry never composes', () {
      const plain = QuickLogEntry(
        id: 'pu1',
        categoryId: '7',
        body: 'note',
        chips: '[]',
        manualText: '',
        timestamp: t0,
      );
      expect(mergedPushUpBody(plain, [_factsLink(t0, t0 + 1200000)]),
          isNull);
    });
  });
}
