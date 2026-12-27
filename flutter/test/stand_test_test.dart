import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/lean_test_metrics.dart';
import 'package:tabs_lab/src/data/lean_test_session.dart';
import 'package:tabs_lab/src/data/lean_test_strings.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/features/tools/lean_test_screen.dart';

// ── Guided stand test (Dec 2026 build) ─────────────────────────────
// Covers what the stand test added on top of the shipped guided lean
// test: automatic heart-rate capture from the existing Health
// Connect read path, one-tap symptom chips, an early stop that
// records why and saves a partial, a baseline the user can end
// early, and the derived figures the result screen and the clinical
// report both read.
//
// The derivation rules here are mirrored by the server's
// test/stand_test_section.test.js: the same fixtures must give the
// same numbers on both sides.

LeanTestSessionStore _memoryStore(Map<String, String> backing) =>
    LeanTestSessionStore.withStorage(
      read: (key) async => backing[key],
      write: (key, value) async => backing[key] = value,
      delete: (key) async => backing.remove(key),
    );

class FakeStandGateway implements LeanTestGateway {
  String? categoryId = '7';
  int nextId = 500;
  bool stageSucceeds = true;
  final List<QuickLogEntry> staged = [];
  List<QuickLogEntry> entries = const [];
  List<HrSample> samples = const [];
  int reads = 0;

  @override
  Future<String?> resolveCategoryId() async => categoryId;

  @override
  Future<String> allocateEntryId() async => '${nextId++}';

  @override
  Future<bool> stageEntry(QuickLogEntry entry) async {
    if (!stageSucceeds) return false;
    staged.add(entry);
    return true;
  }

  @override
  Future<List<QuickLogEntry>> loadEntries() async => entries;

  @override
  Future<List<HrSample>> readHrSamples(String dateStr) async {
    reads++;
    return samples;
  }
}

void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

LeanCapture _cap(int minute, int? hr, {List<String> symptoms = const []}) =>
    LeanCapture(
      minute: minute,
      tMs: DateTime(2026, 12, 20, 9, minute).millisecondsSinceEpoch,
      hr: hr,
      symptoms: symptoms,
    );

void main() {
  // ── Sustained rise ───────────────────────────────────────────────
  group('sustained rise', () {
    test('a steady climb reports the rise both of the two highest '
        'consecutive minutes hold', () {
      final r = leanSustainedRise([
        _cap(1, 90), _cap(3, 100), _cap(5, 104), _cap(7, 106), _cap(10, 108),
      ], 62);
      expect(r!.rise, 44);
      expect(r.fromMinute, 7);
      expect(r.toMinute, 10);
    });

    test('a single spike that falls back is a peak, never a sustained '
        'rise', () {
      final readings = [
        _cap(1, 70), _cap(3, 140), _cap(5, 72), _cap(7, 74), _cap(10, 73),
      ];
      final r = leanSustainedRise(readings, 62);
      expect(r!.rise, 11, reason: 'the 74/73 pair holds; the spike does not');
      expect(r.fromMinute, 7);
      expect(leanPeakOf(readings)!.hr, 140);
      expect(leanPeakOf(readings)!.minute, 3);
    });

    test('noisy readings resolve to the held value, not the noise', () {
      final r = leanSustainedRise([
        _cap(1, 95), _cap(2, 70), _cap(3, 99), _cap(4, 71), _cap(5, 97),
      ], 62);
      expect(r!.rise, 9);
    });

    test('a partial test with two standing minutes still yields one', () {
      expect(leanSustainedRise([_cap(1, 88), _cap(3, 95)], 60)!.rise, 28);
    });

    test('one minute, no baseline, or nothing recorded yields none '
        'rather than a guess', () {
      expect(leanSustainedRise([_cap(1, 120)], 60), isNull);
      expect(leanSustainedRise([_cap(1, 120), _cap(3, 118)], null), isNull);
      expect(leanSustainedRise(const [], 60), isNull);
    });

    test('a minute with no reading is absent from the curve, never a '
        'zero on the chart', () {
      final curve = leanMinuteSeries([_cap(1, 0), _cap(2, null), _cap(3, 96)]);
      expect(curve.length, 1);
      expect(curve.single.minute, 3);
    });

    test('the last reading of a minute stands for that minute', () {
      final curve = leanMinuteSeries([
        LeanCapture(minute: 2, tMs: 1000, hr: 90),
        LeanCapture(minute: 2, tMs: 31000, hr: 97),
      ]);
      expect(curve.single.hr, 97);
    });
  });

  // ── Fresh samples ────────────────────────────────────────────────
  group('automatic sampling', () {
    test('only a sample inside the freshness window stands for a '
        'capture', () {
      const nowMs = 1000000;
      expect(
        leanFreshSample([HrSample(timeMs: nowMs - 20000, bpm: 88)],
            nowMs: nowMs)!.bpm,
        88,
      );
      expect(
        leanFreshSample([
          HrSample(timeMs: nowMs - leanSampleFreshnessMs - 1, bpm: 88),
        ], nowMs: nowMs),
        isNull,
        reason: 'a stale sample leaves the slot empty rather than filling it',
      );
      expect(
        leanFreshSample([HrSample(timeMs: nowMs + 5000, bpm: 88)],
            nowMs: nowMs),
        isNull,
      );
      expect(
        leanFreshSample([HrSample(timeMs: nowMs - 1000, bpm: 0)],
            nowMs: nowMs),
        isNull,
        reason: 'a 0 bpm read is a failed read, never a value',
      );
    });

    test('merging keeps one sample per timestamp, sorted and bounded', () {
      final merged = leanMergeSamples(
        [HrSample(timeMs: 2000, bpm: 70)],
        [HrSample(timeMs: 1000, bpm: 68), HrSample(timeMs: 2000, bpm: 71)],
      );
      expect(merged.map((s) => s.timeMs).toList(), [1000, 2000]);
      expect(merged.last.bpm, 71);
      final many = leanMergeSamples(
        const [],
        [for (var i = 0; i < 400; i++) HrSample(timeMs: i * 1000, bpm: 70 + i)],
        maxSamples: 240,
      );
      expect(many.length, 240);
      expect(many.last.timeMs, 399000, reason: 'the newest are kept');
    });
  });

  // ── Serialization ────────────────────────────────────────────────
  group('record serialization', () {
    test('symptoms, stop reason and baseline length round-trip through '
        'the payload', () {
      final result = LeanTestResult(
        startedAtMs: DateTime(2026, 12, 20, 9).millisecondsSinceEpoch,
        outcome: 'stopped_early',
        stoppedPhase: 'standing',
        stoppedAtMinute: 5,
        stopReason: 'felt_faint',
        baselineMinutes: 5,
        baselineReadings: [_cap(4, 60), _cap(5, 64)],
        checkpoints: [
          _cap(1, 92),
          _cap(3, 104, symptoms: ['Lightheaded', 'Shaky']),
          _cap(5, 108),
        ],
      );
      final back = LeanTestResult.fromPayloadText(jsonEncode(result.toPayload()));
      expect(back, isNotNull);
      expect(back!.stopReason, 'felt_faint');
      expect(back.baselineMinutes, 5);
      expect(back.baselineShortened, isTrue);
      expect(back.isPartial, isTrue);
      expect(back.isComplete, isFalse);
      expect(back.checkpoints[1].symptoms, ['Lightheaded', 'Shaky']);
      expect(back.baselineHr, 62);
      expect(back.sustainedRise!.rise, 42);
      expect(back.peak!.hr, 108);
    });

    test('a record written before the stand test build reads back as '
        'what it is, with nothing invented', () {
      final legacy = {
        'v': 1,
        'kind': 'lean_test',
        'startedAtMs': DateTime(2026, 10, 20, 9).millisecondsSinceEpoch,
        'outcome': 'completed',
        'baseline': {
          'form': 'single',
          'readings': [
            {'minute': 9, 'tMs': 1, 'hr': 70},
          ],
        },
        'checkpoints': [
          {'minute': 0, 'tMs': 2, 'hr': 92},
        ],
        'disclaimerVersion': 2,
      };
      final back = LeanTestResult.fromPayload(legacy)!;
      expect(back.baselineMinutes, isNull);
      expect(back.baselineShortened, isFalse,
          reason: 'a record that does not say is never read as shortened');
      expect(back.stopReason, isNull);
      expect(back.checkpoints.single.symptoms, isEmpty);
      expect(back.sustainedRise, isNull, reason: 'one standing minute only');
    });

    test('a session with a shortened baseline and samples survives a '
        'store round-trip', () async {
      final backing = <String, String>{};
      final store = _memoryStore(backing);
      final base = DateTime(2026, 12, 20, 9).millisecondsSinceEpoch;
      await store.save(LeanTestSession(
        startedAtMs: base,
        restStartedAtMs: base,
        baselineTargetMinutes: 6,
        stopReason: 'symptoms',
        hrSamples: [HrSample(timeMs: base + 1000, bpm: 64)],
      ));
      final back = await store.load();
      expect(back!.baselineTargetMinutes, 6);
      expect(back.baselineShortened, isTrue);
      expect(back.baselineSlots, [5, 6]);
      expect(back.stopReason, 'symptoms');
      expect(back.hrSamples.single.bpm, 64);
    });
  });

  // ── Baseline skip ────────────────────────────────────────────────
  group('baseline skip', () {
    final base = DateTime(2026, 12, 20, 9).millisecondsSinceEpoch;
    LeanTestSession session() =>
        LeanTestSession(startedAtMs: base, restStartedAtMs: base);

    test('the skip is offered only from the five-minute floor', () {
      expect(session().canEndBaselineEarly(base + 4 * 60000), isFalse);
      expect(session().canEndBaselineEarly(base + 5 * 60000), isTrue);
      expect(session().canEndBaselineEarly(base + 10 * 60000), isFalse,
          reason: 'at ten minutes the baseline has ended on its own');
    });

    test('ending early moves both resting slots to the end of the '
        'shortened rest', () {
      final ended = session().endBaselineEarly(base + 6 * 60000);
      expect(ended.baselineTargetMinutes, 6);
      expect(ended.baselineSlots, [5, 6]);
      expect(ended.dueBaselineMinute(base + 6 * 60000), 5);
    });

    test('a full baseline is not marked shortened', () {
      expect(session().baselineShortened, isFalse);
      expect(session().baselineTargetMinutes, leanRestMinutes);
    });
  });

  // ── Owner fencing ────────────────────────────────────────────────
  group('owner fencing', () {
    test('a session saved under one account is never served to '
        'another, across sign-out and account switch', () async {
      final backing = <String, String>{};
      final store = _memoryStore(backing);
      final base = DateTime(2026, 12, 20, 9).millisecondsSinceEpoch;
      store.debugSetBoundOwner('a@fixture.test');
      await store.save(LeanTestSession(
        startedAtMs: base,
        restStartedAtMs: base,
        baselineTargetMinutes: 7,
      ));
      expect((await store.load())!.baselineTargetMinutes, 7);

      // Sign-out: nothing is served while no owner is bound.
      store.debugSetBoundOwner(null);
      expect(await store.load(), isNull);

      // Account switch: B gets nothing of A's, and the blob on disk
      // is untouched for the login enforcement to judge.
      store.debugSetBoundOwner('b@fixture.test');
      expect(await store.load(), isNull);

      // B's load wiped the blob it could not own (the shipped
      // migraine audit-4e rule), so there is nothing left for A
      // either. The guarantee that matters holds: B never saw it.
      store.debugSetBoundOwner('a@fixture.test');
      expect(await store.load(), isNull);
    });
  });

  // ── Guided flow ──────────────────────────────────────────────────
  group('guided flow with a fake heart-rate source', () {
    testWidgets('the standing phase captures automatically from the '
        'existing read path, with no typing', (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      final standingStart = base.add(const Duration(minutes: 11));
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
        standingStartedAtMs: standingStart.millisecondsSinceEpoch,
        baselineCaptures: [_cap(9, 60), _cap(10, 64)],
      ));
      var now = standingStart.add(const Duration(minutes: 2));
      final gateway = FakeStandGateway()
        ..samples = [
          HrSample(timeMs: now.millisecondsSinceEpoch - 5000, bpm: 101),
        ];
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // The live reading renders from the pipeline, not from typing.
      await tester.pump(leanSampleInterval);
      await tester.pump(const Duration(milliseconds: 50));
      expect(gateway.reads, greaterThan(0));
      final saved = await store.load();
      final minute2 = saved!.checkpoints.where((c) => c.minute == 2);
      expect(minute2.length, 1, reason: 'minute 2 captured on its own');
      expect(minute2.single.hr, 101);
      expect(minute2.single.hrSource, 'health_connect');
      expect(find.text(leanAutoHrLine(101)), findsOneWidget);
    });

    testWidgets('a stale pipeline leaves the minute empty and says so, '
        'rather than recording an old number', (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      final standingStart = base.add(const Duration(minutes: 11));
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
        standingStartedAtMs: standingStart.millisecondsSinceEpoch,
      ));
      final now = standingStart.add(const Duration(minutes: 2));
      final gateway = FakeStandGateway()
        ..samples = [
          HrSample(
              timeMs: now.millisecondsSinceEpoch - 10 * 60000, bpm: 99),
        ];
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(leanSampleInterval);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(leanAutoHrWaiting), findsOneWidget);
      expect((await store.load())!.checkpoints, isEmpty);
    });

    testWidgets('symptom chips attach to the minute they were tapped at',
        (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      final standingStart = base.add(const Duration(minutes: 11));
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
        standingStartedAtMs: standingStart.millisecondsSinceEpoch,
        baselineCaptures: [_cap(9, 60), _cap(10, 64)],
        checkpoints: [_cap(3, 100)],
      ));
      final now = standingStart.add(const Duration(minutes: 3));
      final gateway = FakeStandGateway();
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(leanSymptomPrompt), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, 'Lightheaded'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final saved = await store.load();
      final minute3 = saved!.checkpoints.firstWhere((c) => c.minute == 3);
      expect(minute3.symptoms, ['Lightheaded']);
    });

    testWidgets('an early stop mid-test saves a partial with its elapsed '
        'minute and the reason given', (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      final standingStart = base.add(const Duration(minutes: 11));
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
        standingStartedAtMs: standingStart.millisecondsSinceEpoch,
        baselineCaptures: [_cap(9, 60), _cap(10, 64)],
        checkpoints: [_cap(1, 92), _cap(3, 104)],
      ));
      final now = standingStart.add(const Duration(minutes: 4));
      final gateway = FakeStandGateway();
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text(leanS11Action));
      await tester.pumpAndSettle();
      expect(find.text(leanStopHeading(4)), findsOneWidget);
      await tester.tap(find.text(leanStopReasonSymptoms));
      await tester.pumpAndSettle();

      expect(gateway.staged.length, 1);
      final payload = jsonDecode(gateway.staged.single.manualText);
      expect(payload['outcome'], 'stopped_early');
      expect(payload['stoppedAtMinute'], 4);
      expect(payload['stopReason'], 'symptoms');
      expect((payload['checkpoints'] as List).length, 2,
          reason: 'a partial test keeps every value it recorded');

      // The result presents the partial status and its reason.
      expect(find.byKey(const ValueKey('lean_status_pill')), findsOneWidget);
      expect(find.text(leanStatusPartial), findsOneWidget);
      expect(find.text(leanStopReasonSymptoms), findsWidgets);
    });

    testWidgets('the baseline can be ended early, and the record says '
        'the rest was shorter', (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
      ));
      final now = base.add(const Duration(minutes: 6));
      final gateway = FakeStandGateway();
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final skip = find.byKey(const ValueKey('lean_end_baseline_early'));
      expect(skip, findsOneWidget);
      await tester.tap(skip);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final saved = await store.load();
      expect(saved!.baselineTargetMinutes, 6);
      expect(saved.baselineShortened, isTrue);
      expect(find.text(leanBaselineShortLabel(6)), findsOneWidget);
    });

    testWidgets('the result screen shows the sustained rise, the curve '
        'and the reference caption', (tester) async {
      _tallView(tester);
      final store = _memoryStore(<String, String>{});
      final base = DateTime(2026, 12, 20, 9);
      final standingStart = base.add(const Duration(minutes: 11));
      await store.save(LeanTestSession(
        startedAtMs: base.millisecondsSinceEpoch,
        restStartedAtMs: base.millisecondsSinceEpoch,
        standingStartedAtMs: standingStart.millisecondsSinceEpoch,
        baselineCaptures: [_cap(9, 60), _cap(10, 64)],
        checkpoints: [
          for (var m = 0; m < 10; m++) _cap(m, 95 + m),
        ],
      ));
      final now = standingStart.add(const Duration(minutes: 10));
      final gateway = FakeStandGateway()
        ..samples = [
          HrSample(timeMs: now.millisecondsSinceEpoch - 5000, bpm: 105),
        ];
      await tester.pumpWidget(MaterialApp(
        home: LeanTestScreen(
            store: store, gateway: gateway, clock: () => now),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The minute-10 capture lands from the pipeline and closes the
      // test on its own.
      await tester.pump(leanSampleInterval);
      await tester.pumpAndSettle();

      expect(find.text(leanS12Heading), findsOneWidget);
      expect(find.byKey(const ValueKey('lean_sustained_card')), findsOneWidget);
      expect(find.text(leanStatusComplete), findsOneWidget);
      expect(find.byKey(const ValueKey('lean_curve_card')), findsOneWidget);
      expect(find.text(leanCurveHeading), findsOneWidget);
      expect(find.text(leanReferenceCaption), findsOneWidget);
      // Baseline 62; minutes 0..9 are 95..104 and minute 10 is 105,
      // so the held pair is 104/105 → 42.
      expect(find.text(leanSustainedValue(42)), findsOneWidget);
      expect(find.text(leanPeakLine(105, 10)), findsOneWidget);
      // No verdict language reaches the result screen.
      expect(find.textContaining('POTS'), findsNothing);
    });
  });
}
