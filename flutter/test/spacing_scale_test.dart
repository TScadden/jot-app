import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Keeps app spacing on the 4dp grid described in `lib/src/theme/spacing.dart`.
///
/// Off-grid gaps (13, 14, 18, 22 and friends) are what makes two screens look
/// subtly misaligned next to each other, so this test reads the source and
/// fails when a new one appears. It covers the three ways Tabs spaces things:
/// `EdgeInsets` constants, single-axis `SizedBox` spacers, and the `spacing:`
/// argument of `Row`/`Column`/`Wrap`. Sizes (a `SizedBox` with both a width and
/// a height, icon sizes, radii) are not spacing and are not checked.
///
/// If a value genuinely has to sit off the grid — print layouts, optical
/// alignment of a glyph — add the file to `exempt` with a reason.
void main() {
  // Paths are relative to the `flutter/` package root, which is the working
  // directory for `flutter test`.
  const exempt = <String, String>{
    // Print layouts, measured against paper rather than the screen grid.
    'lib/src/data/progress_report_pdf.dart': 'PDF page layout',
    'lib/src/data/spike_report_pdf.dart': 'PDF page layout',
    'lib/src/data/clinician_report_pdf.dart': 'PDF page layout',
    'lib/src/features/settings/designed_report_view.dart': 'PDF page layout',
  };

  /// The 4dp grid, plus 2, 6 and 10 as half steps for tight interiors.
  bool onGrid(double v) =>
      (v <= 10 && v % 2 == 0) || (v >= 12 && v % 4 == 0);

  final insetCall = RegExp(
    r'EdgeInsets(?:Directional)?\.(?:all|symmetric|only|fromLTRB)\(([^()]*)\)',
  );
  final literal = RegExp(r'(?<![\w.])(\d+(?:\.\d+)?)(?![\w.])');
  final spacerBox = RegExp(r'SizedBox\(\s*(?:height|width):\s*(\d+(?:\.\d+)?)\s*\)');
  final spacingArg = RegExp(r'\b(?:run)?[Ss]pacing:\s*(\d+(?:\.\d+)?)');

  test('spacing in lib/src stays on the 4dp scale', () {
    final offenders = <String>[];
    for (final entity in Directory('lib/src').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (exempt.containsKey(path)) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        void check(double v) {
          if (!onGrid(v)) offenders.add('$path:${i + 1}: $v in "${line.trim()}"');
        }

        for (final call in insetCall.allMatches(line)) {
          final args = call.group(1)!;
          // Computed insets (e.g. `EdgeInsets.all(size * 0.16)`) scale with the
          // widget, so there is no fixed step to check.
          if (RegExp(r'[*/+-]').hasMatch(args)) continue;
          for (final value in literal.allMatches(args)) {
            check(double.parse(value.group(1)!));
          }
        }
        for (final m in spacerBox.allMatches(line)) {
          check(double.parse(m.group(1)!));
        }
        for (final m in spacingArg.allMatches(line)) {
          check(double.parse(m.group(1)!));
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'These gaps are off the 4dp spacing scale. Snap each to the '
          'nearest step (see lib/src/theme/spacing.dart):\n'
          '${offenders.join('\n')}',
    );
  });
}
