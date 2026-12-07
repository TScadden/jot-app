// Labs AI intake fallback ship-marker guard (Dec 5, 2026).
//
// Pins the runtime path for `labs_ai_fallback_v1`: the const is
// returned through the LabsAiOutcome instance getter on a runtime
// object the live intake path creates (LabsAiOutcome.fromJson), and
// LabsAiApi.uploadAiIntake consumes the getter before returning.
// A refactor back to a bare const reference would let AOT const-fold
// the string out of libapp.so (the labs_feature_v1 zero-hit lesson);
// these tests fail first. The binary-level check stays in the ship
// lane (grep of the built AAB).
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';

void main() {
  group('labs AI fallback ship marker (runtime path)', () {
    test('marker: labs_ai_fallback_v1 is the package marker', () {
      expect(labsAiFallbackMarker, 'labs_ai_fallback_v1');
    });

    test('outcome: marker flows through the runtime getter', () {
      final outcome = LabsAiOutcome.fromJson(const {
        'document_type': 'lab',
        'status': 'ok',
        'route': 'labs-preview',
        'explanation_id': 'S-01',
        'attempt_id': 'attempt-1',
        'preview': {'rows': [], 'declared_unreadable': []},
      });
      expect(outcome.marker, 'labs_ai_fallback_v1');
      expect(outcome.marker, labsAiFallbackMarker);
      expect(outcome.toString(), contains('labs_ai_fallback_v1'));
    });

    test('outcome: preview rows and unreadables parse with anchors', () {
      final outcome = LabsAiOutcome.fromJson(const {
        'document_type': 'lab',
        'status': 'ok',
        'route': 'labs-preview',
        'explanation_id': 'S-01',
        'attempt_id': 'attempt-2',
        'preview': {
          'rows': [
            {
              'row_id': 1,
              'panel': 'Example Panel',
              'analyte': 'Example Analyte',
              'result_text': '12.00',
              'units': 'example units',
              'flag': '',
              'reference_range': '5-20',
              'report_date': '',
              'source_anchor': {
                'page': 2,
                'region_bbox': [0.1, 0.3, 0.28, 0.33],
                'source_text_snippet': 'Example Analyte 12.00 example units 5-20',
              },
            },
          ],
          'declared_unreadable': [
            {
              'panel': 'Example Panel',
              'analyte': 'Example Unreadable',
              'source_anchor': {
                'page': 2,
                'region_bbox': [0.1, 0.4, 0.29, 0.43],
                'source_text_snippet': 'Example Unreadable',
              },
            },
          ],
        },
      });
      expect(outcome.rows, hasLength(1));
      expect(outcome.rows.single.anchor.page, 2);
      expect(outcome.unreadable, hasLength(1));
      final verified = outcome.rows.single.verifiedJson(
        outcome.rows.single.fields,
      );
      expect(verified['row_id'], 1);
      expect(verified['verified'], isTrue);
      expect(verified['result_text'], '12.00');
    });
  });
}
