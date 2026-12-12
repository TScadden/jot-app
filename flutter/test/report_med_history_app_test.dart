// Medication history — app PDF pickup (follow-up to the server
// package ~/workspace/build-report-med-history/, PR #121).
//
// The server now carries a `medHistory` block on computedMetrics
// (title / framing / emptyLine + entries with Juno-templated
// `line`s, JUNO-RULING.md conditions C1–C6). The app's designed
// PDF renderer must print the section from the block verbatim —
// strings single-sourced from the block, never hard-coded
// app-side (C6) — immediately after "Medication and intervention
// analysis", with the framing immediately under the heading in
// every case including the empty one (C1). An absent block
// renders no section, no placeholder, no error.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';

/// The Tyson anchor block, exactly as the deployed server
/// builder carries it (JUNO-RULING.md Item 3 worked examples,
/// byte-exact): 5 current + 2 stopped.
Map<String, dynamic> tysonMedHistoryJson() => {
      'title': 'Medication history',
      'framing': 'Every medication on his Tabs record, current and stopped.',
      'emptyLine': 'No medications on record in Tabs.',
      'entries': [
        {
          'name': 'BPC-157 Peptide',
          'status': 'current',
          'line':
              'BPC-157 Peptide — Current · On his record since October 6, 2026',
        },
        {
          'name': 'Desvenlafaxine Succinate ER',
          'status': 'current',
          'line': 'Desvenlafaxine Succinate ER — Current · On his record '
              'since October 17, 2026',
        },
        {
          'name': 'Ivabradine',
          'status': 'current',
          'line': 'Ivabradine — Current · On his record since April 2026',
        },
        {
          'name': 'MOTS-c Peptide',
          'status': 'current',
          'line': 'MOTS-c Peptide — Current · On his record since '
              'November 11, 2026',
        },
        {
          'name': 'SS-31 Peptide',
          'status': 'current',
          'line':
              'SS-31 Peptide — Current · On his record since October 6, 2026',
        },
        {
          'name': 'KPV Peptide',
          'status': 'stopped',
          'line': 'KPV Peptide — Stopped October 6, 2026',
        },
        {
          'name': 'Thymosin Alpha Peptide',
          'status': 'stopped',
          'line': 'Thymosin Alpha Peptide — Stopped October 6, 2026 · '
              'On his record since July 6, 2026',
        },
      ],
      'currentCount': 5,
      'stoppedCount': 2,
    };

/// A minimal but complete designed-renderer metrics object (the
/// labs_ai_integration_test metricsJson shape), with one
/// medAnalysis row so the "Medication and intervention analysis"
/// section exists, and an optional medHistory block.
Map<String, dynamic> metricsJson({Object? medHistory}) => {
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
          'thisPeriod': {'value': 59, 'n': 7, 'display': '59'},
          'priorPeriod': {'value': 42, 'n': 7, 'display': '42'},
          'normal': {'value': 57, 'n': 7, 'display': '57'},
          'trend': 'Better',
        },
      ],
      'tally': {
        'worse': 1,
        'better': 2,
        'same': 0,
        'mixed': 0,
        'noData': 0,
        'total': 10,
      },
      'correlations': {'text': 'Sleep and Daily Score move together.'},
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
      'dataAvailability': [
        {
          'source': 'Health Connect',
          'status': 'Available',
          'latestDate': '2026-11-30',
        },
      ],
      'medHistory': ?medHistory,
    };

/// Inflates every FlateDecode stream in a PDF and returns the
/// concatenated literal-string text (the designed_report_pdf_test
/// helper, copied so phrase assertions bind to rendered text).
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

void main() {
  group('medHistory model parsing', () {
    test('absent medHistory key parses to null', () {
      final m = ComputedMetrics.tryParse(metricsJson())!;
      expect(m.medHistory, isNull);
    });

    test('Tyson anchor block parses with Juno strings byte-exact', () {
      final m =
          ComputedMetrics.tryParse(metricsJson(medHistory: tysonMedHistoryJson()))!;
      final h = m.medHistory!;
      expect(h.title, 'Medication history');
      expect(h.framing,
          'Every medication on his Tabs record, current and stopped.');
      expect(h.emptyLine, 'No medications on record in Tabs.');
      expect(h.entries, hasLength(7));
      expect(h.currentCount, 5);
      expect(h.stoppedCount, 2);
      expect(
        [for (final e in h.entries) e.line],
        [
          'BPC-157 Peptide — Current · On his record since October 6, 2026',
          'Desvenlafaxine Succinate ER — Current · On his record since '
              'October 17, 2026',
          'Ivabradine — Current · On his record since April 2026',
          'MOTS-c Peptide — Current · On his record since November 11, 2026',
          'SS-31 Peptide — Current · On his record since October 6, 2026',
          'KPV Peptide — Stopped October 6, 2026',
          'Thymosin Alpha Peptide — Stopped October 6, 2026 · On his '
              'record since July 6, 2026',
        ],
      );
      // The section's rendered lines: framing first (C1), then
      // the entry lines in block order.
      expect(h.sectionLines, [
        'Every medication on his Tabs record, current and stopped.',
        ...[for (final e in h.entries) e.line],
      ]);
    });

    test('empty-entries block renders framing + the ruled empty line', () {
      final block = tysonMedHistoryJson();
      block['entries'] = <Object?>[];
      block['currentCount'] = 0;
      block['stoppedCount'] = 0;
      final m = ComputedMetrics.tryParse(metricsJson(medHistory: block))!;
      expect(m.medHistory, isNotNull);
      expect(m.medHistory!.sectionLines, [
        'Every medication on his Tabs record, current and stopped.',
        'No medications on record in Tabs.',
      ]);
    });
  });

  group('designed PDF pickup', () {
    test('section title sits immediately after the analysis section', () {
      final m =
          ComputedMetrics.tryParse(metricsJson(medHistory: tysonMedHistoryJson()))!;
      final titles = designedReportSectionTitles(m);
      final analysis = titles.indexOf('Medication and intervention analysis');
      expect(analysis, greaterThanOrEqualTo(0));
      expect(titles[analysis + 1], 'Medication history');
    });

    test('absent block adds no title', () {
      final m = ComputedMetrics.tryParse(metricsJson())!;
      expect(designedReportSectionTitles(m),
          isNot(contains('Medication history')));
    });

    test('rendered PDF carries heading, framing, and all 7 entries',
        () async {
      final m =
          ComputedMetrics.tryParse(metricsJson(medHistory: tysonMedHistoryJson()))!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      final text = pdfText(bytes);
      expect(text, contains('MEDICATION HISTORY'));
      expect(text,
          contains('Every medication on his Tabs record, current and stopped.'));
      expect(text, contains('BPC-157 Peptide'));
      expect(text, contains('Desvenlafaxine Succinate ER'));
      expect(text, contains('On his record since April 2026'));
      expect(text, contains('On his record since November 11, 2026'));
      expect(text, contains('KPV Peptide'));
      expect(text, contains('Stopped October 6, 2026'));
      expect(text, contains('Thymosin Alpha Peptide'));
      // Placement: the section prints after the analysis section
      // and before data availability.
      expect(text.indexOf('MEDICATION AND INTERVENTION ANALYSIS'),
          lessThan(text.indexOf('MEDICATION HISTORY')));
      expect(
          text.indexOf('MEDICATION HISTORY'),
          lessThan(
              text.indexOf('DATA AVAILABILITY AND SOURCE FRESHNESS')));
    });

    test('absent block renders nothing new in the PDF', () async {
      final m = ComputedMetrics.tryParse(metricsJson())!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      expect(text, isNot(contains('MEDICATION HISTORY')));
      expect(text, isNot(contains('Every medication on his Tabs record')));
      expect(text, isNot(contains('No medications on record in Tabs.')));
    });

    test('empty block renders the framing and the empty line', () async {
      final block = tysonMedHistoryJson();
      block['entries'] = <Object?>[];
      block['currentCount'] = 0;
      block['stoppedCount'] = 0;
      final m = ComputedMetrics.tryParse(metricsJson(medHistory: block))!;
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      expect(text, contains('MEDICATION HISTORY'));
      expect(text,
          contains('Every medication on his Tabs record, current and stopped.'));
      expect(text, contains('No medications on record in Tabs.'));
    });

    test('strings print from the block, never hard-coded (C6)', () async {
      // A block carrying sentinel strings must render THOSE
      // strings — proof the renderer reads the block instead of
      // its own copies.
      final block = tysonMedHistoryJson();
      block['title'] = 'Sentinel Heading Zqx';
      block['framing'] = 'Sentinel framing line zqx.';
      block['emptyLine'] = 'Sentinel empty line zqx.';
      block['entries'] = <Object?>[];
      block['currentCount'] = 0;
      block['stoppedCount'] = 0;
      final m = ComputedMetrics.tryParse(metricsJson(medHistory: block))!;
      expect(designedReportSectionTitles(m), contains('Sentinel Heading Zqx'));
      final bytes = await buildDesignedReportPdfBytes(
        m,
        generatedAt: DateTime(2026, 11, 30),
      );
      final text = pdfText(bytes);
      expect(text, contains('SENTINEL HEADING ZQX'));
      expect(text, contains('Sentinel framing line zqx.'));
      expect(text, contains('Sentinel empty line zqx.'));
      expect(text, isNot(contains('Every medication on his Tabs record')));
    });
  });
}
