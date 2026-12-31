import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/body_figure_store.dart';

void main() {
  group('figureVariantFromConnections', () {
    test('reads a woman off condition names', () {
      expect(
        figureVariantFromConnections(conditions: ['PCOS', 'POTS']),
        BodyFigureVariant.female,
      );
      expect(
        figureVariantFromConnections(conditions: ['Endometriosis']),
        BodyFigureVariant.female,
      );
    });

    test('reads a woman off medications', () {
      expect(
        figureVariantFromConnections(medications: ['Estradiol 1mg']),
        BodyFigureVariant.female,
      );
    });

    test('reads a man off male-only terms', () {
      expect(
        figureVariantFromConnections(conditions: ['Enlarged prostate']),
        BodyFigureVariant.male,
      );
    });

    test('says nothing when the data says nothing', () {
      expect(
        figureVariantFromConnections(
          conditions: ['POTS', 'MCAS', 'Scoliosis'],
          medications: ['Ivabradine'],
        ),
        isNull,
      );
      expect(figureVariantFromConnections(), isNull);
    });

    test('says nothing when the data contradicts itself', () {
      expect(
        figureVariantFromConnections(
          conditions: ['Prostatitis'],
          medications: ['Estradiol'],
        ),
        isNull,
      );
    });
  });

  group('resolveBodyFigure', () {
    test('the manual switch wins over everything', () {
      expect(
        resolveBodyFigure(
          override: BodyFigureVariant.male,
          profileGender: 'Female',
          conditions: ['PCOS'],
        ),
        BodyFigureVariant.male,
      );
    });

    test('the profile gender wins over the connection signals', () {
      expect(
        resolveBodyFigure(profileGender: 'Male', conditions: ['PCOS']),
        BodyFigureVariant.male,
      );
    });

    test('falls back to the connection signals when gender is blank', () {
      expect(
        resolveBodyFigure(profileGender: '', conditions: ['Endometriosis']),
        BodyFigureVariant.female,
      );
    });

    test('defaults to the man figure when nothing is known', () {
      expect(resolveBodyFigure(), BodyFigureVariant.male);
      expect(
        resolveBodyFigure(profileGender: 'prefer not to say'),
        BodyFigureVariant.male,
      );
    });
  });
}
