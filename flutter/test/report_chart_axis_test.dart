import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';

/// Report charts: a count or an amount never gets a negative axis
/// floor (Dec 28, 2026).
///
/// Found in a real weekly report: the HR spikes bar chart printed a
/// floor of -4 and the calories bar chart a floor of -53. The floor
/// was pinned to zero and then the 8% pad was subtracted from it.
void main() {
  group('reportChartAxisBounds', () {
    test('a count series floors at zero, pad and all', () {
      final b = reportChartAxisBounds(
        values: [51, 47, 44, 26, 48, 46, 43],
        zeroFloor: true,
      );
      expect(b.min, 0);
      expect(b.max, greaterThan(51));
    });

    test('calories: the real series that printed -53', () {
      final b = reportChartAxisBounds(values: [720, 430, 180], zeroFloor: true);
      expect(b.min, 0);
    });

    test('a single-value count series still floors at zero', () {
      final b = reportChartAxisBounds(values: [12], zeroFloor: true);
      expect(b.min, 0);
      expect(b.max, greaterThan(0));
    });

    test('an all-zero count series gets a 1-unit span from zero', () {
      final b = reportChartAxisBounds(values: [0, 0, 0], zeroFloor: true);
      expect(b.min, 0);
      expect(b.max, 1);
    });

    test('a line series keeps its padded range below the minimum', () {
      final b = reportChartAxisBounds(values: [60, 62, 61], zeroFloor: false);
      expect(b.min, lessThan(60));
      expect(b.max, greaterThan(62));
    });

    test('a line series may sit below zero when its values do', () {
      final b = reportChartAxisBounds(values: [-3, 4], zeroFloor: false);
      expect(b.min, lessThan(-3));
    });
  });
}
