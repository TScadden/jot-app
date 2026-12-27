import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/bp_age_norms.dart';

void main() {
  group('reading the profile sex', () {
    test('recognised spellings', () {
      for (final g in ['male', 'Male', ' M ', 'man']) {
        expect(bpNormSexFrom(g), BpNormSex.male, reason: g);
      }
      for (final g in ['female', 'F', 'Woman']) {
        expect(bpNormSexFrom(g), BpNormSex.female, reason: g);
      }
    });

    test('anything the published table cannot speak to is null', () {
      for (final g in [null, '', '  ', 'non-binary', 'other', 'prefer not']) {
        expect(bpNormSexFrom(g), isNull, reason: '$g');
      }
    });
  });

  group('the published averages', () {
    test('each band returns the source value', () {
      expect(
        (bpAgeNorm(30, BpNormSex.male)!.systolic,
            bpAgeNorm(30, BpNormSex.male)!.diastolic),
        (119, 70),
      );
      expect(
        (bpAgeNorm(45, BpNormSex.male)!.systolic,
            bpAgeNorm(45, BpNormSex.male)!.diastolic),
        (124, 77),
      );
      expect(
        (bpAgeNorm(72, BpNormSex.male)!.systolic,
            bpAgeNorm(72, BpNormSex.male)!.diastolic),
        (133, 69),
      );
      expect(
        (bpAgeNorm(30, BpNormSex.female)!.systolic,
            bpAgeNorm(30, BpNormSex.female)!.diastolic),
        (110, 68),
      );
      expect(
        (bpAgeNorm(50, BpNormSex.female)!.systolic,
            bpAgeNorm(50, BpNormSex.female)!.diastolic),
        (122, 74),
      );
      expect(
        (bpAgeNorm(65, BpNormSex.female)!.systolic,
            bpAgeNorm(65, BpNormSex.female)!.diastolic),
        (139, 68),
      );
    });

    test('band edges land in the right band', () {
      expect(bpAgeNorm(18, BpNormSex.male)!.ageBand, '18-39');
      expect(bpAgeNorm(39, BpNormSex.male)!.ageBand, '18-39');
      expect(bpAgeNorm(40, BpNormSex.male)!.ageBand, '40-59');
      expect(bpAgeNorm(59, BpNormSex.male)!.ageBand, '40-59');
      expect(bpAgeNorm(60, BpNormSex.male)!.ageBand, '60 and over');
      expect(bpAgeNorm(45, BpNormSex.female)!.label, 'women 40-59');
    });

    test('no answer without an age, a sex, or an adult age', () {
      expect(bpAgeNorm(null, BpNormSex.male), isNull);
      expect(bpAgeNorm(40, null), isNull);
      expect(bpAgeNorm(12, BpNormSex.female), isNull,
          reason: 'the source covers adults only');
      expect(bpAgeNorm(0, BpNormSex.female), isNull);
      expect(bpAgeNorm(200, BpNormSex.female), isNull);
    });
  });

  group('standing against the age average', () {
    final norm = bpAgeNorm(45, BpNormSex.male)!; // 124 / 77

    test('within the band is typical', () {
      expect(bpNormStanding(124, 77, norm), BpNormStanding.typical);
      expect(bpNormStanding(129, 82, norm), BpNormStanding.typical);
      expect(bpNormStanding(119, 72, norm), BpNormStanding.typical);
    });

    test('clear moves read above or below', () {
      expect(bpNormStanding(142, 92, norm), BpNormStanding.above);
      expect(bpNormStanding(108, 64, norm), BpNormStanding.below);
    });

    test('opposite moves of about the same size read as typical', () {
      expect(bpNormStanding(134, 67, norm), BpNormStanding.typical);
    });

    test('a wide gap between the two numbers is not typical', () {
      // +36 / -31 balances out on paper. It is a systolic 36 points
      // over the published average and must not read as average.
      expect(bpNormStanding(160, 46, norm), BpNormStanding.above);
      expect(bpNormStanding(88, 108, norm), BpNormStanding.below,
          reason: 'past the cap the bigger move decides: -36 systolic');
    });

    test('the line names the group', () {
      expect(
        bpNormStandingLine(BpNormStanding.above, norm),
        'Above average for men 40-59',
      );
      expect(
        bpNormStandingLine(BpNormStanding.typical, norm),
        'About average for men 40-59',
      );
    });
  });

  group('the adult categories', () {
    test('the published cutoffs', () {
      expect(bpCategoryFor(118, 76), BpCategory.normal);
      expect(bpCategoryFor(89, 70), BpCategory.low);
      expect(bpCategoryFor(100, 59), BpCategory.low);
      expect(bpCategoryFor(90, 60), BpCategory.normal,
          reason: 'the low cutoff is strictly under 90 / 60');
      expect(bpCategoryFor(145, 55), BpCategory.stage2,
          reason: 'a high reading with a low diastolic is a high one');
      expect(bpCategoryFor(119, 79), BpCategory.normal);
      expect(bpCategoryFor(120, 78), BpCategory.elevated);
      expect(bpCategoryFor(129, 79), BpCategory.elevated);
      expect(bpCategoryFor(130, 78), BpCategory.stage1);
      expect(bpCategoryFor(118, 80), BpCategory.stage1,
          reason: 'diastolic 80 alone is stage 1');
      expect(bpCategoryFor(139, 89), BpCategory.stage1);
      expect(bpCategoryFor(140, 70), BpCategory.stage2);
      expect(bpCategoryFor(120, 90), BpCategory.stage2);
      expect(bpCategoryFor(181, 80), BpCategory.veryHigh);
      expect(bpCategoryFor(150, 121), BpCategory.veryHigh);
      expect(bpCategoryFor(180, 120), BpCategory.stage2,
          reason: 'the crisis cutoff is strictly over 180 / 120');
    });

    test('the average for older women is NOT in the normal range', () {
      // The reason the category is shown beside the age average: a
      // perfectly average reading for this group is stage 1.
      final norm = bpAgeNorm(65, BpNormSex.female)!;
      expect(bpNormStanding(norm.systolic, norm.diastolic, norm),
          BpNormStanding.typical);
      expect(bpCategoryFor(norm.systolic, norm.diastolic), BpCategory.stage1);
    });

    test('a hypotensive reading is never called the standard range', () {
      // The miss this copy exists to avoid, for POTS users.
      expect(bpCategoryFor(85, 50), BpCategory.low);
      expect(bpCategoryLabel(bpCategoryFor(85, 50)), 'Low');
    });

    test('every category has a label and a detail line', () {
      for (final c in BpCategory.values) {
        expect(bpCategoryLabel(c), isNotEmpty);
        expect(bpCategoryDetail(c), isNotEmpty);
      }
    });
  });
}
