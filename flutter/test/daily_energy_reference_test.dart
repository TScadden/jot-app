import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/body_figure_store.dart';
import 'package:tabs_lab/src/data/daily_energy_reference.dart';

void main() {
  group('daily total energy reference', () {
    test('a full profile gives that person their own whole-day burn', () {
      // Mifflin-St Jeor for a 35-year-old man, 80kg, 180cm:
      // 10*80 + 6.25*180 - 5*35 + 5 = 1755 resting; x1.45 = 2544.75.
      final value = personalDailyTotalEnergyKcal(
        age: 35,
        weightKg: 80,
        heightCm: 180,
        sex: BodyFigureVariant.male,
      );
      expect(value, closeTo(2544.75, 0.01));
    });

    test('a woman of the same body gets a lower reference', () {
      final man = personalDailyTotalEnergyKcal(
        age: 35, weightKg: 70, heightCm: 170, sex: BodyFigureVariant.male);
      final woman = personalDailyTotalEnergyKcal(
        age: 35, weightKg: 70, heightCm: 170, sex: BodyFigureVariant.female);
      expect(woman, lessThan(man!));
      expect(man - woman!, closeTo(166 * 1.45, 0.01));
    });

    test('a missing measurement falls back to the adult average', () {
      expect(personalDailyTotalEnergyKcal(age: 35, weightKg: 80), isNull);
      expect(
        dailyTotalEnergyReference(age: 35, weightKg: 80),
        kTypicalDailyTotalEnergyKcal,
      );
      expect(dailyTotalEnergyReference(), kTypicalDailyTotalEnergyKcal);
    });

    test('nonsense profile values fall back rather than gauge nothing', () {
      // A weight typed in pounds, an impossible age, a height in metres.
      expect(
        personalDailyTotalEnergyKcal(
            age: 35, weightKg: 420, heightCm: 180, sex: BodyFigureVariant.male),
        isNull,
      );
      expect(
        personalDailyTotalEnergyKcal(
            age: 300, weightKg: 80, heightCm: 180, sex: BodyFigureVariant.male),
        isNull,
      );
      expect(
        personalDailyTotalEnergyKcal(
            age: 35, weightKg: 80, heightCm: 1.8, sex: BodyFigureVariant.male),
        isNull,
      );
    });

    test('an unknown sex reads as the app default, a man', () {
      expect(
        personalDailyTotalEnergyKcal(age: 35, weightKg: 80, heightCm: 180),
        personalDailyTotalEnergyKcal(
            age: 35, weightKg: 80, heightCm: 180, sex: BodyFigureVariant.male),
      );
    });

    test('the adult average is the midpoint of 2,500 and 2,000', () {
      expect(kTypicalDailyTotalEnergyKcal, 2250);
    });
  });
}
