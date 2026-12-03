// Built-app-PDF harness (re-furniture package, Bram lane, Step 4).
//
// Feeds the founder payloads to the DESIGNED app PDF renderer in
// both themes and writes the bytes to ../../built_app/ for page
// rendering + eyeball checks. Fix round: the 7-day input is
// ../../result_7day_refreshed.json — the refreshed payload the
// server preview set uses (harness/refresh_7day.js splices the
// new buildLogData narrative into the saved 7-day payload), so
// both preview sets share identical inputs; all-time stays
// ../../result_alltime.json.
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
  // The designed renderer's glyph fonts load through rootBundle;
  // the binding must exist for the asset load to succeed.
  TestWidgetsFlutterBinding.ensureInitialized();
  test('write built app PDFs (7-day + all-time, light + dark)', () async {
    final outDir = Directory('../../built_app')..createSync(recursive: true);
    final cases = <String, ComputedMetrics>{
      '7day': _metrics('../../result_7day_refreshed.json'),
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
