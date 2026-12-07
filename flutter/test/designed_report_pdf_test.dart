// Designed Report package (trial package #3) — Bram's app lane.
//
// Covers: the ACCEPTANCE §1 current-medications defensive filter
// (incl. cached-payload shapes), the new computed-section models
// (§4/§5), grid granularity (§6), the designed PDF renderer
// (structure, themes, no series text dumps), the saved theme
// choice + weekly loader, and the designed in-app view in both
// app modes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/weekly_production.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/features/settings/designed_report_view.dart';

Map<String, dynamic> cell(String display, Object? value) =>
    {'value': value, 'n': 7, 'display': display};

Map<String, dynamic> fixtureJson() => {
      'range': {'start': '2026-11-24', 'end': '2026-11-30', 'days': 7},
      'rangeClass': 'R7',
      'labels': {
        'snapshotTitle': 'Tyson · Weekly snapshot, Nov 24-30, 2026',
        'rangeLabel': 'Weekly (7 Days)',
        'periodColumnHeader': 'This period',
        'priorColumnHeader': 'Prior period',
        'changedSectionTitle': 'What medication changed',
        'gridSectionTitle': 'Day by day',
      },
      'verdict': {
        'headline': 'A mixed week against his usual.',
        'supporting': 'His sleep averaged 6h19m.',
        'tallySentence': 'Of the 10 measures on the scorecard, 5 are worse.',
      },
      'scorecard': [
        {
          'key': 'dailyScore',
          'label': 'Daily Score (avg)',
          'thisPeriod': cell('59', 59),
          'priorPeriod': cell('42', 42),
          'normal': cell('57', 57),
          'trend': 'Better',
        },
        {
          'key': 'hrv',
          'label': 'HRV (RMSSD)',
          'thisPeriod': cell('60 ms', 60),
          'priorPeriod': cell('44 ms', 44),
          'normal': cell('53 ms', 53),
          'trend': 'Better',
        },
        {
          'key': 'sleepVsNeed',
          'label': 'Sleep vs his need',
          'thisPeriod': cell('6h19m (59%)', 379),
          'priorPeriod': cell('7h04m (65%)', 424),
          'normal': cell('10h46m (his Sleep Need)', 646),
          'trend': 'Worse',
        },
      ],
      'tally': {'worse': 1, 'better': 2, 'same': 0, 'mixed': 0, 'noData': 0, 'total': 10},
      'notableDays': [
        {
          'date': '2026-11-24',
          'slots': ['hardest'],
          'facts': {'score': 41, 'peakHr': 178},
        },
      ],
      'medChanges': {
        'inWindow': [
          {
            'drugName': 'Ivabradine',
            'kind': 'doseChange',
            'fromDose': '5mg',
            'toDose': '7.5mg',
            'changeDate': '2026-11-26',
          },
        ],
        'latestPrior': [],
        'currentMedications': [
          {
            'name': 'Desvenlafaxine ER',
            'dose': '100 mg',
            'frequency': 'Once daily',
            'isPresent': true,
            'endDate': 'present',
            'updatedAt': 200,
          },
          // Closed duplicate of the same drug+dose — older, dropped
          // by the same-drug latest-updatedAt rule only if the key
          // matches; here the dose differs, so the endDate rule is
          // what must drop it.
          {
            'name': 'Desvenlafaxine ER',
            'dose': '50 mg',
            'frequency': 'Once daily',
            'isPresent': true,
            'endDate': '2026-10-01',
            'updatedAt': 100,
          },
          {
            'name': 'KPV',
            'dose': '500 mcg',
            'frequency': '',
            'isPresent': false,
          },
          {
            'name': 'Thymosin Alpha',
            'dose': '0.05',
            'frequency': '',
            'isPresent': 'false', // string flag, cached-payload shape
          },
          {
            'name': 'Ivabradine',
            'dose': '7.5mg',
            'frequency': 'Twice daily',
            'isPresent': true,
            'endDate': 'present',
          },
          {
            'name': 'Old Med',
            'dose': '10 mg',
            'frequency': 'Once daily',
            // isPresent absent; past endDate must still drop it.
            'endDate': '2026-01-15',
          },
          {
            'name': 'Archived Med',
            'dose': '5 mg',
            'frequency': '',
            'isArchived': true,
            'isPresent': true,
          },
        ],
      },
      'grid': [
        for (var d = 24; d <= 30; d++)
          {
            'date': '2026-11-$d',
            'score': {'state': 'value', 'value': 50 + d},
            'flare': {'state': 'value', 'value': true},
            'feeling': {'state': 'value', 'value': 3},
          },
      ],
      'questionAnchors': [],
      'questions': ['Should the ivabradine dose continue?'],
      'charts': {
        'series': {
          'hrv': [
            for (var i = 0; i < 7; i++)
              {
                'date': '2026-11-${24 + i}',
                'value': 55.123456789 + i,
              },
          ],
          'spikeCount': [
            for (var i = 0; i < 7; i++)
              {'date': '2026-11-${24 + i}', 'value': i % 3},
          ],
          'calories': [
            for (var i = 0; i < 7; i++)
              {'date': '2026-11-${24 + i}', 'value': 2100 + i * 37},
          ],
          'bloodPressure': [
            {'date': '2026-11-25', 'value': 122, 'systolic': 122, 'diastolic': 77},
            {'date': '2026-11-28', 'value': 118, 'systolic': 118, 'diastolic': 75},
          ],
          'sleepMinutes': [
            for (var i = 0; i < 7; i++)
              {'date': '2026-11-${24 + i}', 'value': 380 + i * 5},
          ],
        },
        'normalRef': {
          'hrv': {'value': 53, 'display': '53 ms'},
        },
      },
      'correlations': {'text': 'Sleep and Daily Score move together.'},
      'patterns': {
        'status': 'completed',
        'findings': [
          {'label': 'Sleep dip', 'evidence': 'Two short nights.', 'avenue': 'Discuss sleep.'},
        ],
      },
      'focus': {
        'labels': ['Sleep', 'HRV'],
        'printedLine': 'Focus for this report: Sleep and HRV.',
        'source': 'inferred',
      },
      'improvementsConcerns': {
        'better': ['HRV 60 ms, above his normal of 53 ms'],
        'worse': ['Sleep averaged 6h19m a night'],
      },
      'longTermTrends': [
        {'metric': 'Daily Score', 'earlier': '58', 'recent': '56', 'direction': 'Same'},
      ],
      'medAnalysis': [
        {
          'name': 'Ivabradine',
          'dose': '7.5mg',
          'frequency': 'Twice daily',
          'startedOrChanged': 'Dose increased on Nov 26, 2026.',
          'picture': 'Resting HR averaged 61 bpm after the change.',
          'overlap': '',
        },
      ],
      'logData': [
        {'label': 'Flare logs', 'evidence': 'Logged on 5 of 7 days.', 'avenue': ''},
      ],
      'dataAvailability': [
        {'source': 'Health Connect', 'status': 'Available', 'latestDate': '2026-11-30'},
        {'source': 'Manual BP logs', 'status': 'Available', 'latestDate': '2026-11-28'},
      ],
      'patientSummary': {
        'conditions': ['POTS', 'MCAS'],
        'keyFacts': 'Sleep Need: 10h46m',
      },
    };

ComputedMetrics fixture() => ComputedMetrics.tryParse(fixtureJson())!;

/// Inflates every FlateDecode stream in a PDF and returns the
/// concatenated content-stream text (enough to assert what the
/// renderer actually drew as text).
String pdfText(List<int> bytes) {
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final start = _indexOf(bytes, 'stream', i);
    if (start < 0) break;
    var dataStart = start + 6;
    if (dataStart < bytes.length && bytes[dataStart] == 13) dataStart++;
    if (dataStart < bytes.length && bytes[dataStart] == 10) dataStart++;
    final end = _indexOf(bytes, 'endstream', dataStart);
    if (end < 0) break;
    try {
      final decoded = ZLibDecoder().convert(bytes.sublist(dataStart, end));
      final content = latin1.decode(decoded, allowInvalid: true);
      // The pdf package emits one literal string per word
      // fragment ([(Word)]TJ); join them with spaces so phrase
      // assertions bind to the rendered text.
      for (final m in RegExp(r'\((?:\\.|[^\\()])*\)').allMatches(content)) {
        out
          ..write(m
              .group(0)!
              .substring(1, m.group(0)!.length - 1)
              .replaceAll(r'\(', '(')
              .replaceAll(r'\)', ')'))
          ..write(' ');
      }
    } catch (_) {
      // Not a flate stream (e.g. an embedded font) — skip.
    }
    i = end + 9;
  }
  return out.toString();
}

int _indexOf(List<int> bytes, String needle, int from) {
  final n = needle.codeUnits;
  outer:
  for (var i = from; i + n.length <= bytes.length; i++) {
    for (var j = 0; j < n.length; j++) {
      if (bytes[i + j] != n[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// One painted card fragment (a `cardPiece` fill) recovered
/// from a page content stream: the piece's clip box in page
/// space, and the painted rounded rect's vertical extent in
/// piece-local coordinates (clip = [0, 0, w, h], y bottom-up —
/// the pdf package's canvas convention).
class _CardFragment {
  _CardFragment(
      this.pageBottom, this.width, this.height, this.rectMinY, this.rectMaxY);

  /// Clip bottom edge in page coordinates (bottom-up).
  final double pageBottom;

  /// Clip width (the piece's width).
  final double width;

  /// Clip height (the piece's height).
  final double height;

  /// Painted rect's lowest y in piece-local coordinates.
  final double rectMinY;

  /// Painted rect's highest y in piece-local coordinates.
  final double rectMaxY;

  double get pageTop => pageBottom + height;
}

/// Decompressed page content streams (the streams carrying
/// path operators), in file order — the pdf package writes
/// pages sequentially, so stream order is page order.
List<String> pdfPageStreams(List<int> bytes) {
  final pages = <String>[];
  var i = 0;
  while (true) {
    final start = _indexOf(bytes, 'stream', i);
    if (start < 0) break;
    var dataStart = start + 6;
    if (dataStart < bytes.length && bytes[dataStart] == 13) dataStart++;
    if (dataStart < bytes.length && bytes[dataStart] == 10) dataStart++;
    final end = _indexOf(bytes, 'endstream', dataStart);
    if (end < 0) break;
    try {
      final content = latin1.decode(
          ZLibDecoder().convert(bytes.sublist(dataStart, end)),
          allowInvalid: true);
      if (content.contains(' re') && content.contains(' W')) {
        pages.add(content);
      }
    } catch (_) {
      // Not a flate stream (e.g. an embedded font) — skip.
    }
    i = end + 9;
  }
  return pages;
}

/// Recovers every card-fragment FILL from one page stream.
///
/// A fragment paints as: nested translations `cm` placing the
/// piece on the page (the last piece's 13.5pt bottom margin
/// rides as an extra translation inside the chain), then
/// `0 0 w h re W n` (clip to the piece), then the rounded-rect
/// path closed by `f` (the stroke pass repeats the clip but
/// closes with `S` and is skipped). Piece positions are
/// recovered by walking the stream's operators with a
/// graphics-state stack (q/Q) and accumulating translations —
/// the only way to locate a piece exactly, since its slot
/// position and its painted position differ by the margin.
/// The path's bbox in piece-local coordinates tells which
/// ends are closed (rect edge coincides with the clip edge)
/// and which are open (rect extends 12pt past the clip edge).
List<_CardFragment> _cardFragments(String stream) {
  // Blank literal-string contents (length-preserving) so
  // prose cannot fake operators in the walk below.
  final stripped = stream.replaceAllMapped(
    RegExp(r'\((?:\\.|[^\\()])*\)'),
    (m) => '(${''.padRight(m.group(0)!.length - 2)})',
  );
  // Pass 1: locate every card-width clip and its page-space
  // origin.
  final tokenRe = RegExp(r'\S+');
  final tokens = tokenRe.allMatches(stripped).toList();
  final clips = <(double, double, double, int)>[]; // y, w, h, endOffset
  var cx = 0.0;
  var cy = 0.0;
  final stateStack = <(double, double)>[];
  var operands = <double>[];
  // Index of a clip candidate recorded at `re`, confirmed
  // only when `W n` follows it directly; any other operator
  // in between drops it (a plain rect path is not a clip).
  var pendingClip = -1;
  void dropPending() {
    if (pendingClip >= 0) {
      clips.removeAt(pendingClip);
      pendingClip = -1;
    }
  }

  for (final tok in tokens) {
    final t = tok.group(0)!;
    final v = double.tryParse(t);
    if (v != null) {
      operands.add(v);
      if (operands.length > 8) operands.removeAt(0);
      continue;
    }
    switch (t) {
      case 'q':
        stateStack.add((cx, cy));
      case 'Q':
        if (stateStack.isNotEmpty) {
          final s = stateStack.removeLast();
          cx = s.$1;
          cy = s.$2;
        }
      case 'cm':
        if (operands.length >= 6) {
          final m = operands.sublist(operands.length - 6);
          if (m[0] == 1 && m[1] == 0 && m[2] == 0 && m[3] == 1) {
            cx += m[4];
            cy += m[5];
          }
        }
        operands = [];
      case 're':
        dropPending();
        if (operands.length >= 4 &&
            operands[operands.length - 4] == 0 &&
            operands[operands.length - 3] == 0) {
          clips.add((
            cy,
            operands[operands.length - 2],
            operands[operands.length - 1],
            tok.end,
          ));
          pendingClip = clips.length - 1;
        }
        operands = [];
      case 'W':
        operands = [];
      case 'n':
        pendingClip = -1; // `W n` seen: the candidate is a clip.
        operands = [];
      default:
        dropPending();
        operands = [];
    }
  }
  dropPending();
  // Pass 2: for each confirmed card clip, parse the fill path
  // that follows it in the original stream.
  final frags = <_CardFragment>[];
  for (final clip in clips) {
    final pageBottom = clip.$1;
    final w = clip.$2;
    final h = clip.$3;
    // Card pieces are wide (the content column is 523.28pt
    // on A4; a piece narrower than its card is itself a
    // defect the caller asserts on) — chart cells, pills and
    // the page background fall outside this band.
    if (w < 300 || w > 540) continue;
    // The fill path follows the clip and closes with ` f`;
    // if an ` S` (stroke) closes first, this clip belongs to
    // the stroke pass — skip it.
    final rest = stream.substring(clip.$4);
    final fIdx = rest.indexOf(' f');
    final sIdx = rest.indexOf(' S');
    if (fIdx < 0 || fIdx > 1200) continue;
    if (sIdx >= 0 && sIdx < fIdx) continue;
    final pathTokens = rest
        .substring(0, fIdx)
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var curves = 0;
    var nums = <double>[];
    void eatPair() {
      if (nums.length < 2) return;
      final x = nums[nums.length - 2];
      final y = nums[nums.length - 1];
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }

    for (final t in pathTokens) {
      final v = double.tryParse(t);
      if (v != null) {
        nums.add(v);
        continue;
      }
      if (t == 'm' || t == 'l') {
        eatPair();
      } else if (t == 'c') {
        curves++;
        // Three (x, y) pairs: two control points + endpoint.
        final all = nums;
        nums = [];
        for (var k = 0; k + 1 < all.length; k += 2) {
          nums = [all[k], all[k + 1]];
          eatPair();
        }
      }
      nums = [];
    }
    // A card fragment's rounded rect has exactly 4 corner
    // curves and spans the clip's full width.
    if (curves != 4) continue;
    if ((maxX - minX - w).abs() > 1.5) continue;
    // One entry per piece (the fill); a duplicate clip box
    // would mean a second pass slipped through.
    if (frags.any((f) => f.pageBottom == pageBottom && f.height == h)) {
      continue;
    }
    frags.add(_CardFragment(pageBottom, w, h, minY, maxY));
  }
  return frags;
}

/// One filled rounded-rect path recovered from a page stream:
/// a path with exactly 4 curves, closed by ` f`.
class _FilledRoundedRect {
  _FilledRoundedRect(this.width, this.height, this.pageMinX, this.pageMinY);
  final double width;
  final double height;
  final double pageMinX;
  final double pageMinY;
}

/// Recovers every filled rounded-rect path from one page
/// stream, walking q/Q/cm translations like [_cardFragments]
/// does. Width/height are the path bbox (scaled by the current
/// transform); cardPiece fills are in piece-local coordinates,
/// so their width is still the piece width.
List<_FilledRoundedRect> _filledRoundedRects(String stream) {
  final stripped = stream.replaceAllMapped(
    RegExp(r'\((?:\\.|[^\\()])*\)'),
    (m) => '(${''.padRight(m.group(0)!.length - 2)})',
  );
  final tokens = RegExp(r'\S+').allMatches(stripped).toList();
  var cx = 0.0;
  var cy = 0.0;
  var sx = 1.0;
  var sy = 1.0;
  final stack = <(double, double, double, double)>[];
  var operands = <double>[];
  var pts = <(double, double)>[];
  var curves = 0;
  final out = <_FilledRoundedRect>[];
  void resetPath() {
    pts = [];
    curves = 0;
  }

  for (final tok in tokens) {
    final t = tok.group(0)!;
    final v = double.tryParse(t);
    if (v != null) {
      operands.add(v);
      if (operands.length > 12) operands.removeAt(0);
      continue;
    }
    switch (t) {
      case 'q':
        stack.add((cx, cy, sx, sy));
      case 'Q':
        if (stack.isNotEmpty) {
          final s = stack.removeLast();
          cx = s.$1;
          cy = s.$2;
          sx = s.$3;
          sy = s.$4;
        }
      case 'cm':
        if (operands.length >= 6) {
          final m = operands.sublist(operands.length - 6);
          // Only axis-aligned transforms occur in these streams.
          cx += m[4] * sx;
          cy += m[5] * sy;
          sx *= m[0];
          sy *= m[3];
        }
        operands = [];
      case 'm':
      case 'l':
        if (operands.length >= 2) {
          pts.add(
              (operands[operands.length - 2], operands[operands.length - 1]));
        }
        operands = [];
      case 'c':
        curves++;
        final all = List<double>.from(operands);
        for (var k = 0; k + 1 < all.length; k += 2) {
          pts.add((all[k], all[k + 1]));
        }
        operands = [];
      case 'v':
      case 'y':
        curves++;
        final all = List<double>.from(operands);
        for (var k = 0; k + 1 < all.length; k += 2) {
          pts.add((all[k], all[k + 1]));
        }
        operands = [];
      case 're':
        // Plain rect path (0 curves) — record its corners so a
        // following paint op does not inherit stale points.
        if (operands.length >= 4) {
          final o = operands.sublist(operands.length - 4);
          pts.add((o[0], o[1]));
          pts.add((o[0] + o[2], o[1] + o[3]));
        }
        operands = [];
      case 'f':
        if (curves == 4 && pts.isNotEmpty) {
          var minX = double.infinity, maxX = double.negativeInfinity;
          var minY = double.infinity, maxY = double.negativeInfinity;
          for (final p in pts) {
            if (p.$1 < minX) minX = p.$1;
            if (p.$1 > maxX) maxX = p.$1;
            if (p.$2 < minY) minY = p.$2;
            if (p.$2 > maxY) maxY = p.$2;
          }
          out.add(_FilledRoundedRect((maxX - minX) * sx.abs(),
              (maxY - minY) * sy.abs(), minX * sx + cx, minY * sy + cy));
        }
        resetPath();
        operands = [];
      case 'S':
      case 's':
      case 'B':
      case 'b':
      case 'B*':
      case 'b*':
      case 'n':
      case 'W':
        resetPath();
        operands = [];
      default:
        operands = [];
    }
  }
  return out;
}

void main() {
  group('current-medications defensive filter (ACCEPTANCE §1)', () {
    test('drops isPresent false, string false, past endDate, archived', () {
      final m = fixture();
      final names = [for (final med in m.currentMedications) med.name];
      expect(names, ['Desvenlafaxine ER', 'Ivabradine']);
      expect(m.currentMedications.first.dose, '100 mg');
    });

    test('ivabradine prints dose and frequency exactly as stored', () {
      final m = fixture();
      final iva = m.currentMedications.firstWhere((e) => e.name == 'Ivabradine');
      expect(iva.designedLine, 'Ivabradine 7.5mg · Twice daily');
      expect(iva.isPresent, isTrue);
    });

    test('blank frequency prints nothing extra', () {
      const med = ComputedMedication(name: 'BPC-157', dose: '0.05', frequency: '');
      expect(med.designedLine, 'BPC-157 0.05');
      expect(med.listLine, 'BPC-157 0.05');
    });

    test('same-drug duplicates keep the latest updatedAt', () {
      final kept = filterCurrentMedications([
        const ComputedMedication(
            name: 'Drug', dose: '10 mg', frequency: 'Once daily', updatedAt: 5),
        const ComputedMedication(
            name: 'Drug', dose: '10 mg', frequency: 'Twice daily', updatedAt: 9),
      ], asOf: DateTime(2026, 12, 1));
      expect(kept, hasLength(1));
      expect(kept.single.frequency, 'Twice daily');
    });

    test('sleep renders compact', () {
      expect(formatSleepCompact(426), '7h6m');
      expect(formatSleepCompact(45), '45m');
    });

    test('dedupe collapses dose spacing and leading-zero spellings '
        '(server parity, Vera C8)', () {
      final kept = filterCurrentMedications([
        const ComputedMedication(
            name: 'Drug', dose: '10mg', frequency: 'Once daily', updatedAt: 5),
        const ComputedMedication(
            name: 'Drug', dose: '10 mg', frequency: 'Twice daily', updatedAt: 9),
        const ComputedMedication(
            name: 'Peptide', dose: '.05', frequency: '', updatedAt: 5),
        const ComputedMedication(
            name: 'Peptide', dose: '0.05', frequency: '', updatedAt: 9),
      ], asOf: DateTime(2026, 12, 1));
      expect(kept, hasLength(2));
      expect(
          kept.firstWhere((m) => m.name == 'Drug').frequency, 'Twice daily');
      expect(kept.firstWhere((m) => m.name == 'Peptide').dose, '0.05');
    });

    test('tryParse judges currency as of the range end, not device-now '
        '(Vera C8)', () {
      final j = fixtureJson();
      j['range'] = {'start': '2026-10-25', 'end': '2026-10-31', 'days': 7};
      (j['medChanges'] as Map<String, dynamic>)['currentMedications'] = [
        {
          'name': 'Kept Med',
          'dose': '5 mg',
          'frequency': 'Once daily',
          // Ends Nov 16: after the range end (Oct 31) but before
          // any plausible device "now" for this test — only the
          // range-end asOf keeps it.
          'endDate': '2026-11-16',
        },
      ];
      final m = ComputedMetrics.tryParse(j)!;
      expect([for (final med in m.currentMedications) med.name],
          contains('Kept Med'));
    });
  });

  group('new computed sections (§4/§5/§6)', () {
    test('focus, sections, availability freshness parse', () {
      final m = fixture();
      expect(m.focus.labels, ['Sleep', 'HRV']);
      expect(m.focus.printedLine, 'Focus for this report: Sleep and HRV.');
      expect(m.focus.source, 'inferred');
      expect(m.improvementsConcerns.better, hasLength(1));
      expect(m.longTermTrends.single.metric, 'Daily Score');
      expect(m.medAnalysis.single.titleLine, 'Ivabradine 7.5mg · Twice daily');
      expect(m.logData.single.label, 'Flare logs');
      expect(m.dataAvailability.first.latestDate, '2026-11-30');
      expect(m.dataAvailability.first.line,
          contains('Latest: November 30, 2026'));
    });

    test('chart series include spikeCount, calories, split BP', () {
      final m = fixture();
      final keys = [for (final s in m.chartSeriesList) s.key];
      expect(
          keys,
          containsAll([
            'hrv',
            'spikeCount',
            'calories',
            'bloodPressureSystolic',
            'bloodPressureDiastolic',
            'sleepMinutes',
          ]));
      final sys =
          m.chartSeriesList.firstWhere((s) => s.key == 'bloodPressureSystolic');
      expect(sys.title, 'Blood pressure (systolic)');
      expect(sys.points.map((p) => p.value), [122, 118]);
      final dia = m.chartSeriesList
          .firstWhere((s) => s.key == 'bloodPressureDiastolic');
      expect(dia.points.map((p) => p.value), [77, 75]);
      final sleep = m.chartSeriesList.firstWhere((s) => s.key == 'sleepMinutes');
      expect(sleep.formatValue(426), '7h6m');
    });

    test('granularity derives day/week/month and honors the carried value', () {
      expect(fixture().gridGranularity, 'day');
      final monthJson = fixtureJson();
      monthJson['range'] = {'start': '2025-11-24', 'end': '2026-11-30', 'days': 372};
      monthJson['gridRollup'] = {
        'granularity': 'month',
        'buckets': [
          {
            'start': '2026-10-01',
            'end': '2026-10-31',
            'days': 31,
            'cells': {
              'dailyScore': {'state': 'value', 'value': 55, 'display': '55'},
            },
          },
          {
            'start': '2026-11-01',
            'end': '2026-11-30',
            'days': 30,
            'cells': {
              'dailyScore': {'state': 'value', 'value': 57, 'display': '57'},
            },
          },
        ],
      };
      final mm = ComputedMetrics.tryParse(monthJson)!;
      expect(mm.gridGranularity, 'month');
      expect(mm.designedGridTitle, 'Month by month');
    });

    test('top-level gridGranularity wins over derivation', () {
      final j = fixtureJson();
      j['gridGranularity'] = 'week';
      final m = ComputedMetrics.tryParse(j)!;
      expect(m.gridGranularity, 'week');
      expect(m.designedGridTitle, 'Week by week');
    });

    test('display-date endDate drops a discontinued med', () {
      // Mason confirmed production endDate shapes: the literal
      // 'present' or a display date like 'Nov 16, 2026'.
      expect(parseMedEndDate('Nov 16, 2026'), DateTime(2026, 11, 16));
      expect(parseMedEndDate('2026-11-16'), DateTime(2026, 11, 16));
      const gone = ComputedMedication(
        name: 'Stopped Med',
        dose: '5 mg',
        frequency: '',
        isPresent: true,
        endDate: 'Nov 16, 2026',
      );
      expect(gone.isCurrentAt(DateTime(2026, 12, 1)), isFalse);
      const current = ComputedMedication(
        name: 'Current Med',
        dose: '5 mg',
        frequency: '',
        isPresent: true,
        endDate: 'present',
      );
      expect(current.isCurrentAt(DateTime(2026, 12, 1)), isTrue);
    });
  });

  group('designed PDF renderer', () {
    test('marker string is the gate literal', () {
      expect(designedReportPdfV1, 'designedReportPdfV1');
    });

    test('renders the ruled sections, no series text dumps', () async {
      final bytes = await buildDesignedReportPdfBytes(
        fixture(),
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      for (final title in [
        'PATIENT SUMMARY',
        'VERDICT',
        'SCORECARD',
        'WHAT MEDICATION CHANGED',
        'MEDICATION AND INTERVENTION ANALYSIS',
        'LOG DATA',
        'DATA AVAILABILITY AND SOURCE FRESHNESS',
      ]) {
        expect(text, contains(title), reason: title);
      }
      // No comma-serialized series and no raw float precision.
      expect(text, isNot(contains('55.123456789')));
      expect(text, isNot(contains('56.123456789')));
      expect(text, isNot(matches(RegExp(r'\d+\.\d{4,}'))));
      // The current-med truth: no dropped meds print as current.
      expect(text, isNot(contains('KPV')));
      expect(text, isNot(contains('Thymosin')));
    });

    test('dark theme renders a valid PDF', () async {
      final bytes = await buildDesignedReportPdfBytes(
        fixture(),
        generatedAt: DateTime(2026, 11, 30),
        theme: ReportPdfThemeChoice.dark,
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(bytes.length, greaterThan(2000));
      expect(pdfText(bytes), contains('SCORECARD'));
    });

    test('buildReportPdfBytes routes v2 snapshots to the designed renderer',
        () async {
      const snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs: 0,
        logEntries: [],
        categoriesMap: {},
      );
      final bytes = await buildReportPdfBytes(
        snap.withComputedMetrics(fixture()),
        aiSummary: null,
        isRawFallback: false,
        pdfTheme: ReportPdfThemeChoice.dark,
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(pdfText(bytes), contains('SCORECARD'));
    });

    test('section titles follow the topical order', () {
      final titles = designedReportSectionTitles(fixture());
      expect(titles.first, 'Patient summary');
      // Juno F1 (Ruling 1.4): the disclaimer lives inside the
      // Verdict block — there is no Disclaimer section title.
      expect(titles, isNot(contains('Disclaimer')));
      expect(titles.last, 'Data availability and source freshness');
      expect(titles.indexOf('Scorecard'),
          lessThan(titles.indexOf('Charts')));
      expect(titles.indexOf('Charts'),
          lessThan(titles.indexOf('Day by day')));
    });

    test('a section taller than a page falls back to spanning and '
        'still generates (Vera C5)', () async {
      final j = fixtureJson();
      j['logData'] = [
        for (var i = 0; i < 60; i++)
          {
            'label': 'Log item $i',
            'evidence': 'Evidence line for item $i.',
            'avenue': '',
          },
      ];
      final m = ComputedMetrics.tryParse(j)!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('Log item 0'));
      expect(text, contains('Log item 59'));
    });

    test('sections running to many pages still generate: the '
        'fallback-chain guarantee is that a long section whose '
        'chunks each fit a page never crashes generation '
        '(Vera round-2 Finding 2)', () async {
      final j = fixtureJson();
      // Patterns with 60 findings: a section several pages
      // tall, every chunk a bounded paragraph. The
      // keep-together arrangement cannot hold it; the flow
      // build renders it (and the spanning last resort stands
      // behind the flow build for the same shape). A single
      // chunk taller than a page is beyond every build in
      // pdf 3.12.0 (measured in the fix round: nested prose
      // never splits) — no builder emits one, and the
      // guarantee is not claimed for it.
      j['patterns'] = {
        'status': 'completed',
        'findings': [
          for (var i = 0; i < 60; i++)
            {
              'label': 'Finding $i',
              'evidence': 'Evidence sentence for finding $i. ' * 6,
              'avenue': '',
            },
        ],
      };
      final m = ComputedMetrics.tryParse(j)!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('Finding 0'));
      expect(text, contains('Finding 59'));
      expect(pdfPageStreams(bytes).length, greaterThanOrEqualTo(4));
    });

    test('card fragments cap the correct ends: a head piece '
        'closes at the top and runs open at the bottom, a last '
        'piece the reverse (Vera round-2 Finding 1)', () async {
      // Rendered-geometry regression test: the first round-2
      // build anchored the fragment rect's shift to the wrong
      // side (the painter assumed a top-down canvas; the pdf
      // canvas is bottom-up), so every head piece rendered
      // closed at the BOTTOM and every last piece open at the
      // bottom. Text and coverage checks cannot see which end
      // of a fragment is rounded — this test parses the drawn
      // geometry out of the generated PDF and asserts the caps
      // directly.
      final bytes = await buildDesignedReportPdfBytes(
        fixture(),
        generatedAt: DateTime(2026, 11, 30),
      );
      final pages = pdfPageStreams(bytes);
      expect(pages, isNotEmpty);
      var heads = 0;
      var lasts = 0;
      for (final page in pages) {
        final frags = _cardFragments(page)
          ..sort((a, b) => b.pageBottom.compareTo(a.pageBottom));
        // Every piece of every card spans the full card
        // width (coordinator Finding 3: a piece whose content
        // is one short Text — the scorecard/LT footnote pieces
        // measured 415.128 / 404.679pt against the card's
        // 523.28pt in the round-2 evidence PDFs — painted its
        // fill and border at the text's width, so the card's
        // closing fragment stepped in from the right edge).
        if (frags.isNotEmpty) {
          final cardWidth =
              frags.map((f) => f.width).reduce((a, b) => a > b ? a : b);
          for (final f in frags) {
            expect(f.width, closeTo(cardWidth, 0.6),
                reason: 'every card fragment spans the full '
                    'card width');
          }
        }
        // Group contiguous fragments into card stacks: pieces
        // of one card touch (the next piece's top is the
        // previous piece's bottom); separate cards are divided
        // by the 13.5pt card gap.
        final stacks = <List<_CardFragment>>[];
        for (final f in frags) {
          if (stacks.isNotEmpty) {
            final above = stacks.last.last;
            if ((above.pageBottom - f.pageTop).abs() <= 0.6) {
              stacks.last.add(f);
              continue;
            }
          }
          stacks.add([f]);
        }
        for (var s = 0; s < stacks.length; s++) {
          final stack = stacks[s];
          if (stack.length < 2) continue;
          // The first stack on a page may be the continuation
          // of a card from the previous page — its top piece
          // is not necessarily a head, so it is not asserted.
          // Every later stack begins a new card on this page,
          // so its top piece IS a head: closed at the top
          // (rect reaches the clip's top edge), open at the
          // bottom (rect runs 12pt past the clip's bottom).
          if (s > 0) {
            final head = stack.first;
            heads++;
            expect(head.rectMaxY, closeTo(head.height, 0.6),
                reason: 'head piece must close at the top');
            expect(head.rectMinY, closeTo(-12, 0.6),
                reason: 'head piece must run open at the bottom');
          }
          // A stack followed by another stack on the same page
          // ends on this page: its bottom piece is the card's
          // last piece — open at the top, closed at the bottom.
          if (s < stacks.length - 1) {
            final last = stack.last;
            lasts++;
            expect(last.rectMaxY, closeTo(last.height + 12, 0.6),
                reason: 'last piece must run open at the top');
            expect(last.rectMinY, closeTo(0, 0.6),
                reason: 'last piece must close at the bottom');
          }
        }
      }
      // Non-vacuity: the fixture's flowed sections must have
      // exercised both caps.
      expect(heads, greaterThanOrEqualTo(2));
      expect(lasts, greaterThanOrEqualTo(2));
    });

    test('disclaimer prints as the final-page footer, never as '
        'a section', () async {
      final bytes = await buildDesignedReportPdfBytes(
        fixture(),
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      // The ruled disclaimer text is present (final-page footer)…
      expect(text, contains('not a diagnosis'));
      // …and no DISCLAIMER section title exists anywhere.
      expect(text, isNot(contains('DISCLAIMER')));
    });
  });

  group('theme choice persistence + weekly loader', () {
    test('saved choice round-trips, default Light', () async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      expect(await store.getReportPdfTheme(), 'light');
      expect(await loadSavedReportPdfTheme(store), ReportPdfThemeChoice.light);
      await store.setReportPdfTheme('dark');
      expect(await store.getReportPdfTheme(), 'dark');
      expect(await loadSavedReportPdfTheme(store), ReportPdfThemeChoice.dark);
    });

    test('focus correction labels round-trip on device', () async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      expect(await store.getReportFocusLabels(), isNull);
      await store.setReportFocusLabels(['Sleep', 'HRV']);
      expect(await store.getReportFocusLabels(), ['Sleep', 'HRV']);
    });
  });

  group('designed in-app view', () {
    Future<void> pumpView(WidgetTester tester, Brightness brightness) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: DesignedReportPage(metrics: fixture()),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('renders the designed sections in app Light mode',
        (tester) async {
      await pumpView(tester, Brightness.light);
      // Re-furniture: section labels print small-caps uppercase.
      expect(find.text('PATIENT SUMMARY'), findsOneWidget);
      expect(find.text('SCORECARD'), findsOneWidget);
      expect(find.text('Focus for this report: Sleep and HRV.'),
          findsOneWidget);
      expect(find.text('Not right? Change focus'), findsNothing,
          reason: 'no correction callback was wired in this pump');
      // No comma-serialized chart text anywhere in the view.
      expect(find.textContaining('55.123456789'), findsNothing);
    });

    testWidgets(
        'R3: a BP-only payload titles its only chart card CHARTS, '
        'not CHARTS, CONTINUED', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final j = fixtureJson();
      j['charts'] = {
        'series': {
          'bloodPressure': [
            {
              'date': '2026-11-25',
              'value': 122,
              'systolic': 122,
              'diastolic': 77,
            }
          ],
        },
      };
      final metrics = ComputedMetrics.tryParse(j)!;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: DesignedReportPage(metrics: metrics),
      ));
      await tester.pumpAndSettle();
      // Bring the chart into view in the report's ListView.
      await tester.scrollUntilVisible(
        find.text('BLOOD PRESSURE'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('BLOOD PRESSURE'), findsOneWidget);
      expect(find.text('CHARTS'), findsOneWidget);
      expect(find.text('CHARTS, CONTINUED'), findsNothing);
    });

    testWidgets('renders in app Dark mode with the correction affordance',
        (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      List<String>? saved;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: DesignedReportPage(
          metrics: fixture(),
          onFocusCorrection: (labels) async => saved = labels,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('VERDICT'), findsOneWidget);
      expect(find.text('Not right? Change focus'), findsOneWidget);
      await tester.tap(find.text('Not right? Change focus'));
      await tester.pumpAndSettle();
      expect(find.text('Change focus'), findsOneWidget);
      await tester.tap(find.text('Save focus'));
      await tester.pumpAndSettle();
      expect(saved, ['Sleep', 'HRV']);
    });
  });

  // Vera C2 regression net: REAL server output shape end-to-end.
  // The fixture is Vera's capture of Mason's buildComputedMetrics
  // JSON (vera/cm_7d.json, Dec 1, 2026) — the server's own key
  // names, not shapes invented in this repo. Its two medAnalysis
  // 'Daily Score NaN' strings (Mason's C1 bug, fixed server-side)
  // are replaced with the same display form carrying the
  // fixture's own score, so the assertions below bind the app's
  // parsing of the post-fix shape. If a server field is renamed,
  // THIS group fails — that is its job.
  group('cross-lane: real server computedMetrics shape (Vera C2)', () {
    Map<String, dynamic> serverJson() => jsonDecode(
        File('test/fixtures/server_computed_metrics_7d.json')
            .readAsStringSync()) as Map<String, dynamic>;

    test('long-term trends read earlierDisplay/recentDisplay + labels',
        () {
      final m = ComputedMetrics.tryParse(serverJson())!;
      expect(m.longTermTrends, hasLength(5));
      for (final r in m.longTermTrends) {
        expect(r.earlier, isNotEmpty, reason: r.metric);
        expect(r.recent, isNotEmpty, reason: r.metric);
      }
      expect(
          m.longTermTrends
              .firstWhere((r) => r.metric == 'Resting heart rate')
              .earlier,
          '62 bpm');
      expect(m.longTermEarlierLabel, 'Earlier (about 90 days)');
      expect(m.longTermRecentLabel, 'Last 30 days');
    });

    test('med analysis composes Before/After from the display pair', () {
      final m = ComputedMetrics.tryParse(serverJson())!;
      final iva =
          m.medAnalysis.firstWhere((r) => r.name == 'Ivabradine');
      expect(iva.picture,
          'Before: Daily Score 71 (14 days before) · '
          'After: Daily Score 71 (14 days after)');
      final des = m.medAnalysis
          .firstWhere((r) => r.name == 'Desvenlafaxine Succinate ER');
      expect(des.picture, 'Before: — · After: —');
    });

    test('top-level overlapStatement parses and renders', () async {
      final j = serverJson();
      (j['medAnalysis'] as Map<String, dynamic>)['overlapStatement'] =
          'OVERLAPX and OVERLAPY fall in overlapping comparison '
          'windows. The records cannot separate them.';
      final m = ComputedMetrics.tryParse(j)!;
      expect(m.medAnalysisOverlap, contains('OVERLAPX'));
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(pdfText(bytes), contains('OVERLAPX'));
    });

    test('improvements/concerns keep the server display values', () {
      final m = ComputedMetrics.tryParse(serverJson())!;
      expect(m.improvementsConcerns.worse.single,
          'Sleep vs his need: 7h23m (92% of his need) '
          '(his normal: 8h00m (his Sleep Need))');
    });

    test('availability parses from the server key with freshness', () {
      final m = ComputedMetrics.tryParse(serverJson())!;
      expect(m.dataAvailability, hasLength(3));
      final bp = m.dataAvailability
          .firstWhere((e) => e.source == 'Blood pressure');
      expect(bp.status, 'Available (2 records)');
      expect(bp.latestDate, '2026-11-27');
      expect(bp.line,
          'Blood pressure: Available (2 records) · '
          'Latest: November 27, 2026');
      expect(m.dataAvailability.first.source, 'Logs');
    });

    test('rendered PDF carries the server values in every section',
        () async {
      final m = ComputedMetrics.tryParse(serverJson())!;
      expect(
          [for (final med in m.currentMedications) med.name],
          containsAll(
              ['Desvenlafaxine Succinate ER', 'Ivabradine', 'BPC-157 Peptide']));
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      // Long-term trends values + the server's own column label
      // (re-furniture: band headers print uppercase).
      expect(text, contains('EARLIER (ABOUT 90 DAYS)'));
      // Med-analysis before/after as a narrative sentence
      // (re-furniture: composed from the row's display pair).
      expect(text,
          contains('Daily Score averaged 71 in the 14 days before'));
      // Improvements line with its values.
      expect(text, contains('Sleep vs his need: 7h23m'));
      // Availability in the compact humanized form
      // (re-furniture: `Name · N records, latest Mon D`).
      expect(text, contains('Blood pressure · 2 records'));
      expect(text, contains('latest Nov 27'));
      // Disclaimer as the final-page footer line; no Disclaimer
      // section and none inside the Verdict.
      expect(text, contains('not a diagnosis'));
      expect(text, isNot(contains('DISCLAIMER')));
      expect(designedReportSectionTitles(m),
          isNot(contains('Disclaimer')));
    });
  });

  // Fix round — Vera app C1–C6 / Juno app R1–R5 regression net.
  group('fix round (Vera C1–C6, Juno R1–R5)', () {
    Map<String, dynamic> founderRow(String name, String soc,
            {String? changeDate,
            String before = '—',
            String after = '—',
            String dose = ''}) =>
        {
          'name': name,
          'dose': dose,
          'startedOrChanged': soc,
          'changeDate': changeDate,
          'beforeDisplay': before,
          'afterDisplay': after,
        };

    test('C4/R4: med-analysis paragraphs compose byte-equal to '
        'the server forms', () {
      String para(Map<String, dynamic> j) =>
          ComputedMedAnalysisRow.fromJson(j).narrativeParagraph;
      expect(
          para(founderRow(
              'BPC-157 Peptide', 'BPC-157 Peptide: dose decreased, 0.5 → 0.05',
              changeDate: '2026-11-11',
              before: 'Daily Score 61 (14 days before)',
              after: 'Daily Score 50 (14 days after)')),
          'Dose decreased from 0.5 to 0.05 on November 11, 2026. '
          'Daily Score averaged 61 in the 14 days before the '
          'decrease and 50 in the 14 days after.');
      expect(
          para(founderRow(
              'SS-31 Peptide', 'SS-31 Peptide: started October 6, 2026')),
          'No change. Taking it since October 6, 2026.');
      expect(
          para(founderRow('Ivabradine',
              'Ivabradine: frequency changed, Once daily → Twice daily',
              changeDate: '2026-11-30',
              before: 'Daily Score 50 (14 days before)',
              after: 'Daily Score 62 (14 days after)')),
          'Frequency changed from Once daily to Twice daily on '
          'November 30, 2026. Daily Score averaged 50 in the 14 '
          'days before the change and 62 in the 14 days after.');
      expect(
          para(founderRow('MOTS-c Peptide', 'MOTS-c Peptide 0.10: started',
              changeDate: '2026-11-11',
              before: 'Daily Score 61 (14 days before)',
              after: 'Daily Score 50 (14 days after)')),
          'Started November 11, 2026. Daily Score averaged 61 in '
          'the 14 days before and 50 in the 14 days after.');
      expect(
          para(founderRow('Desvenlafaxine Succinate ER',
              'Desvenlafaxine Succinate ER: dose increased, 50 mg → 100 mg',
              changeDate: '2026-11-11',
              before: 'Daily Score 61 (14 days before)',
              after: 'Daily Score 50 (14 days after)')),
          'Dose increased from 50 mg to 100 mg on November 11, '
          '2026. Daily Score averaged 61 in the 14 days before '
          'the increase and 50 in the 14 days after.');
      // Bare 'No change.' only when no start date is carried.
      expect(
          para(founderRow('BPC-157 Peptide',
              'BPC-157 Peptide: on the current list; no change on record')),
          'No change.');
    });

    test('R4f: analysis dose spacing; summary forms unchanged', () {
      const iva = ComputedMedAnalysisRow(name: 'Ivabradine', dose: '7.5mg');
      expect(iva.analysisSubhead, 'Ivabradine 7.5 mg');
      expect(iva.designedSubhead, 'Ivabradine 7.5mg');
      const med =
          ComputedMedication(name: 'Ivabradine', dose: '7.5mg', frequency: 'Twice daily');
      expect(med.analysisParenLine, 'Ivabradine 7.5 mg (twice daily)');
      expect(med.parenLine, 'Ivabradine 7.5mg (twice daily)');
      expect(med.designedLine, 'Ivabradine 7.5mg · Twice daily');
    });

    test('C1: combined BP renders at exactly 1 reading, with '
        'the readings-count note', () {
      final j = fixtureJson();
      (j['charts'] as Map<String, dynamic>)['series']['bloodPressure'] = [
        {'date': '2026-11-25', 'value': 122, 'systolic': 122, 'diastolic': 77},
      ];
      final m = ComputedMetrics.tryParse(j)!;
      final bp = m.designedChartSeries
          .firstWhere((s) => s.key == 'bloodPressure');
      expect(bp.plottedCount, 1);
      expect(bp.chartNote, 'Systolic and diastolic, 1 reading on record');
      // The fixture's 2-reading form pluralizes.
      final bp2 = fixture()
          .designedChartSeries
          .firstWhere((s) => s.key == 'bloodPressure');
      expect(bp2.plottedCount, 2);
      expect(bp2.chartNote,
          'Systolic and diastolic, 2 readings on record');
    });

    test('R5: chart notes carry units and the fixed sub-notes', () {
      ComputedChartSeries series(String key, double? ref) =>
          ComputedChartSeries(
              key: key,
              title: ComputedChartSeries.titles[key] ?? key,
              points: const [],
              normalRef: ref);
      expect(series('minutesOver100', 104.4).chartNote,
          'Dashed line: his usual (104 min)');
      expect(series('restingHr', 62).chartNote,
          'Dashed line: his usual (62 bpm)');
      expect(series('hrv', 52.7).chartNote,
          'Dashed line: his usual (53 ms)');
      expect(series('peakHr', 199).chartNote,
          'Dashed line: his usual (199 bpm)');
      expect(series('dailyScore', 56.9).chartNote,
          'Dashed line: his usual (57)');
      expect(series('spikeCount', null).chartNote,
          'Spikes over 100 bpm per day');
      expect(series('calories', null).chartNote,
          'Daily calories as recorded (kcal)');
    });

    test('C2: designedLogData passes carried narrative verbatim '
        'and never duplicates Period overview', () {
      final j = fixtureJson();
      j['logData'] = {
        'totalEntries': 56,
        'daysLogged': 7,
        'items': [
          {
            'label': 'Period overview',
            'evidence': '56 entries were logged across 7 days.',
          },
          {
            'label': 'General',
            'evidence': '30 entries were logged in the General '
                'category, across 7 days in this period.',
            'count': 30,
          },
          {
            'label': 'Corrections',
            'evidence': '7 entries were corrected after logging. '
                'Corrections were logged on Nov 27, Nov 28, Nov 30.',
            'count': 7,
          },
        ],
      };
      final m = ComputedMetrics.tryParse(j)!;
      final items = m.designedLogData;
      expect(
          items.where((i) => i.label == 'Period overview'), hasLength(1));
      expect(items.first.evidence, '56 entries were logged across 7 days.');
      expect(
          items.firstWhere((i) => i.label == 'General').evidence,
          '30 entries were logged in the General category, across '
          '7 days in this period.');
      expect(items.firstWhere((i) => i.label == 'Corrections').evidence,
          contains('Nov 27, Nov 28, Nov 30.'));
    });

    test('C2 fallback: stale count-form payload composes one '
        'overview and keeps carried evidence', () {
      final j = fixtureJson();
      j['logData'] = {
        'totalEntries': 4,
        'daysLogged': 4,
        'items': [
          {
            'label': 'Medication',
            'evidence': '4 entries logged in this period.',
            'count': 4,
          },
        ],
      };
      final m = ComputedMetrics.tryParse(j)!;
      final items = m.designedLogData;
      expect(
          items.where((i) => i.label == 'Period overview'), hasLength(1));
      expect(items.first.label, 'Period overview');
      expect(items.first.evidence, contains('Tyson logged 4 entries'));
      expect(items.last.evidence, '4 entries logged in this period.');
    });

    test('notable days: statsProse is the server stat set '
        '(no Sleep value)', () {
      const d = ComputedNotableDay(
        date: '2026-11-26',
        facts: {
          'score': 63,
          'minutesOver100': 159,
          'minutesOver120': 45,
          'peakHr': 178,
          'hrv': 61,
          'rhr': 61,
          'sleepMinutes': 354,
          'palpitationsText': 'strong palpitations',
        },
      );
      expect(
          d.statsProse,
          '159 min over 100 · 45 min over 120 · Peak HR 178 · '
          'HRV 61 · Resting HR 61 · Palpitations logged');
    });

    testWidgets('C5/R2 + C3/R3 in the view: None listed and the '
        'long-term footnote print', (tester) async {
      final j = fixtureJson();
      (j['patientSummary'] as Map<String, dynamic>)['conditions'] = [];
      final m = ComputedMetrics.tryParse(j)!;
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: DesignedReportPage(metrics: m),
      ));
      await tester.pumpAndSettle();
      expect(find.text('None listed'), findsOneWidget);
      expect(find.text(weeklyV2LongTermNote), findsOneWidget);
    });
  });

  // Round-3 fix round — Dex P0/P1 findings, Vera adjudication.
  group('round-3 fix round (Dex P0/P1, Vera adjudication)', () {
    test('T1: splitProseChunks unit pins', () {
      // Short text → one identical segment.
      expect(splitProseChunks('Two short nights.'),
          ['Two short nights.']);
      expect(splitProseChunks(''), isEmpty);
      expect(splitProseChunks('   \n  '), isEmpty);

      // Long multi-sentence text → every segment ≤1500 and
      // join(' ') restores the whitespace-normalized original.
      final sentence =
          'His sleep averaged 6h19m against a need of 10h46m. ';
      final longText = sentence * 120; // ≈6,000 chars
      final segs = splitProseChunks(longText);
      expect(segs.length, greaterThan(1));
      for (final s in segs) {
        expect(s.length, lessThanOrEqualTo(1500));
        expect(s, s.trim());
        expect(s, isNotEmpty);
      }
      expect(segs.join(' '),
          longText.replaceAll(RegExp(r'\s+'), ' ').trim());

      // One 8,000-char spaceless token → hard splits at the
      // bound; join('') restores it exactly.
      final token = 'abcdefghij' * 800; // 8,000 chars, no spaces
      expect(token.length, 8000);
      final tokenSegs = splitProseChunks(token);
      expect(tokenSegs.length, greaterThan(1));
      for (final s in tokenSegs) {
        expect(s.length, lessThanOrEqualTo(1500));
      }
      expect(tokenSegs.join(''), token);

      // A >1500-char single sentence with spaces splits at word
      // boundaries: no segment starts or ends mid-word.
      final words = [for (var i = 0; i < 400; i++) 'word$i'];
      final oneSentence = '${words.join(' ')}.';
      expect(oneSentence.length, greaterThan(1500));
      final wordSegs = splitProseChunks(oneSentence);
      expect(wordSegs.length, greaterThan(1));
      final wordSet = words.toSet();
      for (final s in wordSegs) {
        expect(s.length, lessThanOrEqualTo(1500));
        expect(s, s.trim());
        for (final tok in s.split(' ')) {
          expect(wordSet, contains(tok.replaceAll('.', '')),
              reason: 'segment token "$tok" is a whole word');
        }
      }
      expect(wordSegs.join(' '), oneSentence);
    });

    test('T2: Verdict flows — a ≥6,992-char supporting passage '
        'generates (P0-1)', () async {
      final j = fixtureJson();
      // DEVIATION from the brief's example sentence, measured
      // and reported: the brief's example ('His sleep averaged
      // 6h19m against a need of 10h46m. ' × 140) is digit-dense,
      // and at 10pt Helvetica the digits are wide — probed on
      // this tree (tally emptied, Verdict-only fixture), that
      // sentence crosses the single-piece page limit between
      // 5,967 (generates) and 6,477 chars (TooManyPages), so at
      // ≥6,992 chars its passage ALONE exceeds a page. That is
      // the guarantee's stated exclusion (a single chunk taller
      // than a page), not P0-1, and no headChunks fix can make
      // it generate. This pin therefore uses a digit-light
      // sentence totalling ≥6,992 chars, at a length inside
      // Vera's measured P0-1 window: its passage fits a page
      // as its own piece (the post-fix pass below proves it)
      // while the combined keepTogether card still throws
      // pre-fix (mutation M1 proves that side — at 111 reps /
      // 6,993 chars the combined card still fit a page and M1
      // did NOT fail, so the length sits at 120 reps, where
      // the passage alone fits but the card does not).
      final supporting =
          'His rest was fitful, it left him tired, and the day felt flat. ' *
              120;
      expect(supporting.length, greaterThanOrEqualTo(6992));
      (j['verdict'] as Map<String, dynamic>)['supporting'] = supporting;
      final m = ComputedMetrics.tryParse(j)!;
      // Pre-fix (keepTogether: true) this throws in all tiers.
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('A mixed week against his usual.'));
      expect(
          text,
          contains(
              'Of the 10 measures on the scorecard, 5 are worse.'));
      expect(
          text,
          contains(
              'His rest was fitful, it left him tired, and the day felt flat'));
    });

    test('T3: Patterns — an ~8,000-char evidence generates with '
        'head and tail markers (P0-2/P0-3)', () async {
      final j = fixtureJson();
      final evidence = 'EVIDENCESTART opening marker sentence. '
          '${'The night was short and broken by waking. ' * 185}'
          'Closing sentence EVIDENCEEND.';
      expect(evidence.length, greaterThan(7500));
      j['patterns'] = {
        'status': 'completed',
        'findings': [
          {'label': 'Long finding', 'evidence': evidence, 'avenue': 'Discuss sleep.'},
        ],
      };
      final m = ComputedMetrics.tryParse(j)!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('EVIDENCESTART'));
      expect(text, contains('EVIDENCEEND'));
    });

    test('T4: Log data — an ~8,000-char evidence generates with '
        'head and tail markers (P0-2/P0-3)', () async {
      final j = fixtureJson();
      final evidence = 'LOGSTART opening marker sentence. '
          '${'Entries were logged through the evening hours. ' * 170}'
          'Closing sentence LOGEND.';
      expect(evidence.length, greaterThan(7500));
      j['logData'] = [
        {'label': 'Flare logs', 'evidence': evidence, 'avenue': ''},
      ];
      final m = ComputedMetrics.tryParse(j)!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('LOGSTART'));
      expect(text, contains('LOGEND'));
    });

    test('T5: closed cards paint at full card width — patterns '
        'unavailable and patterns empty (P1 :1184)', () async {
      // Calibrated pre-fix (Vera + round-3 dump): the Patterns
      // card painted 458.0pt wide (unavailable) and 287.9pt
      // (empty) against the card width 523.28pt.
      //
      // The assertion is narrowed to the Patterns page (the
      // page whose stream contains the section title text)
      // because legit paths elsewhere pollute the band: table
      // band rows inside other cards paint at the inner width
      // 493.28pt and can exceed 30pt tall when a header wraps
      // (a 493.28 × 31.42pt band row is present in these very
      // fixtures), so a document-wide pin would false-positive
      // on table furniture, not cards.
      for (final patterns in [
        {'status': 'unavailable'},
        {'status': 'completed', 'findings': <dynamic>[]},
      ]) {
        final j = fixtureJson();
        j['patterns'] = patterns;
        final m = ComputedMetrics.tryParse(j)!;
        final bytes = await buildDesignedReportPdfBytes(
          m,
          generatedAt: DateTime(2026, 11, 30),
        );
        final pages = pdfPageStreams(bytes);
        final patternsPages = [
          for (final p in pages)
            if (p.contains('PATTERNS')) p,
        ];
        expect(patternsPages, isNotEmpty,
            reason: 'the Patterns page must be found ($patterns)');
        var sawFullWidth = false;
        for (final page in patternsPages) {
          final rects = _filledRoundedRects(page);
          for (final r in rects) {
            if ((r.width - 523.28).abs() <= 0.6) sawFullWidth = true;
            if (r.height >= 30) {
              expect(r.width, greaterThanOrEqualTo(522),
                  reason: 'no tall filled rounded rect on the '
                      'Patterns page is narrower than the card: '
                      'w=${r.width} h=${r.height} ($patterns)');
            }
          }
        }
        // Non-vacuity: a ≈523.28-wide fill exists in the doc.
        expect(sawFullWidth, isTrue,
            reason: 'a full-width card fill must exist ($patterns)');
        final allRects = [
          for (final p in pages) ..._filledRoundedRects(p),
        ];
        expect(
            allRects.any((r) => (r.width - 523.28).abs() <= 0.6),
            isTrue);
      }
    });

    test('T6: Charts — a card2-only payload titles its only '
        'card CHARTS, not CHARTS, CONTINUED (P1)', () async {
      final j = fixtureJson();
      final charts = j['charts'] as Map<String, dynamic>;
      final series = charts['series'] as Map<String, dynamic>;
      // Reduce the series to ONLY bloodPressure entries (in
      // place — the fixture's nested maps carry inferred types
      // that reject a replacement map literal).
      series.removeWhere((k, _) => k != 'bloodPressure');
      expect(series.keys, ['bloodPressure']);
      final m = ComputedMetrics.tryParse(j)!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('BLOOD PRESSURE')); // non-vacuity
      expect(text, contains('CHARTS'));
      expect(text, isNot(contains('CHARTS, CONTINUED')));
    });

    test('T7: scorecard header fallback is range-neutral when '
        'labels omit the column headers (P1)', () async {
      final j = fixtureJson();
      final labels = j['labels'] as Map<String, dynamic>;
      labels.remove('periodColumnHeader');
      labels.remove('priorColumnHeader');
      final m = ComputedMetrics.tryParse(j)!;
      expect(m.periodColumnHeader, 'This period');
      expect(m.priorColumnHeader, 'Prior period');
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      expect(text, contains('THIS PERIOD'));
      expect(text, isNot(contains('THIS WEEK')));
    });
  });
}
