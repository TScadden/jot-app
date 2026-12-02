// Built-app-PDF harness (re-furniture package, Bram lane, Step 4).
//
// Feeds the founder payloads (../../result_7day.json and
// ../../result_alltime.json computed_metrics) to the DESIGNED app
// PDF renderer in both themes and writes the bytes to
// ../../built_app/ for page rendering + eyeball checks.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';

ComputedMetrics _metrics(String file) {
  final doc = jsonDecode(File(file).readAsStringSync())
      as Map<String, dynamic>;
  final m = ComputedMetrics.tryParse(doc['computed_metrics']);
  if (m == null) throw StateError('$file did not parse');
  return m;
}

void main() {
  test('write built app PDFs (7-day + all-time, light + dark)', () async {
    final outDir = Directory('../../built_app')..createSync(recursive: true);
    final cases = <String, ComputedMetrics>{
      '7day': _metrics('../../result_7day.json'),
      'alltime': _metrics('../../result_alltime.json'),
    };
    for (final entry in cases.entries) {
      for (final theme in ReportPdfThemeChoice.values) {
        final bytes = await buildDesignedReportPdfBytes(
          entry.value,
          generatedAt: DateTime(2026, 12, 2),
          theme: theme,
        );
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        File('${outDir.path}/app_${entry.key}_${theme.savedValue}.pdf')
            .writeAsBytesSync(bytes);
      }
    }
  });
}
