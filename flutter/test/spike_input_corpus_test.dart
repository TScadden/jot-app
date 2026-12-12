import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/spike_input.dart';

/// S2 — Spikes input send, T1: the corpus parity harness.
///
/// Driven from the SHARED corpus `test/fixtures/spike_corpus.json`
/// (byte-identical to the server harness's copy — DESIGN §5a).
/// For every case:
///
/// (a) the REAL phone walk ([computeDailyHrSpikeSummary]) yields
///     the case's `expectedCount` — an independent confirmation of
///     the corpus against the phone;
/// (b) the extracted `spikeHighMs` multiset ([extractSpikeHighMs]),
///     fed through the DESIGN §3 step-4 rule as the server will run
///     it, yields the SAME count.
///
/// The empty-input day (`expectedCount` null) has no count to
/// compare: its fixture holds no samples, the walk yields no
/// summary, and the extraction yields ABSENCE (null), never `[]`.

/// The DESIGN §3 step-4 rule over a timestamp multiset, written
/// independently of the phone walk: sort ascending; a reading opens
/// an event when its time is STRICTLY after `eventEndMs`; every
/// reading sets `eventEndMs = t + 300000`. Duplicates are kept.
int stepFourCount(List<int> highMs) {
  final sorted = List<int>.of(highMs)..sort();
  var events = 0;
  int? eventEndMs;
  for (final t in sorted) {
    if (eventEndMs == null || t > eventEndMs) events++;
    eventEndMs = t + 300000;
  }
  return events;
}

class _Case {
  final String name;
  final List<HrSample> samples;
  final int? expectedCount;
  const _Case(this.name, this.samples, this.expectedCount);
}

List<_Case> _loadCorpus() {
  final raw = File('test/fixtures/spike_corpus.json').readAsBytesSync();
  final decoded = jsonDecode(utf8.decode(raw)) as List<dynamic>;
  return [
    for (final c in decoded.cast<Map<String, dynamic>>())
      _Case(
        c['name'] as String,
        [
          for (final s in (c['samples'] as List).cast<Map<String, dynamic>>())
            HrSample(
                timeMs: (s['tMs'] as num).toInt(),
                bpm: (s['bpm'] as num).toInt()),
        ],
        (c['expectedCount'] as num?)?.toInt(),
      ),
  ];
}

void main() {
  final corpus = _loadCorpus();

  test('corpus loads: 19 cases, null expectedCount only on the '
      'empty-input day', () {
    expect(corpus, hasLength(19));
    final nullCases =
        corpus.where((c) => c.expectedCount == null).map((c) => c.name);
    expect(nullCases, ['empty-input-day']);
  });

  test('the step-4 reference rule pins the exact boundary', () {
    // A reading at exactly eventEndMs stays in-event; +1 opens anew.
    expect(stepFourCount([0, 300000]), 1);
    expect(stepFourCount([0, 300001]), 2);
    expect(stepFourCount([5, 5, 5]), 1);
    expect(stepFourCount([300001, 0]), 2);
    expect(stepFourCount(const []), 0);
  });

  group('T1 corpus parity — per case', () {
    for (final c in corpus) {
      test(c.name, () {
        final summary = computeDailyHrSpikeSummary(c.samples);
        final highMs = extractSpikeHighMs(c.samples);
        // Machine-readable row for the HANDOFF table.
        final walk = summary?.spikeCount;
        final rule = highMs == null ? 0 : stepFourCount(highMs);
        // ignore: avoid_print
        print('CORPUS_ROW\t${c.name}\twalk=$walk\trule='
            '${highMs == null ? 'absent' : rule}\texpected=${c.expectedCount}');

        if (c.expectedCount == null) {
          // Empty-input day: fixture shape + absence representation.
          expect(c.samples, isEmpty, reason: 'empty-input fixture shape');
          expect(summary, isNull, reason: 'no data → no summary, no count');
          expect(highMs, isNull, reason: 'absence, never []');
          return;
        }

        // (a) The real phone walk confirms the corpus.
        expect(summary, isNotNull);
        expect(walk, c.expectedCount,
            reason: 'PHONE WALK DISAGREES WITH CORPUS: ${c.name}');

        // The extraction is exactly the bpm>0 && bpm>=100 multiset.
        final expectedMultiset = [
          for (final s in c.samples)
            if (s.bpm > 0 && s.bpm >= 100) s.timeMs,
        ]..sort();
        expect(
            highMs == null ? <int>[] : (List<int>.of(highMs)..sort()),
            expectedMultiset);

        // (b) The extracted multiset through the step-4 rule.
        expect(rule, c.expectedCount,
            reason: 'EXTRACTED-RULE COUNT DISAGREES: ${c.name}');
        // Zero-count days carry no input at all (absence).
        if (c.expectedCount == 0) expect(highMs, isNull);
      });
    }
  });
}
