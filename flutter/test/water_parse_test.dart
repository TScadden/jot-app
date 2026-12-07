// Water / Liquid Intake — parser matrix (SPEC "Parser grammar";
// ACCEPTANCE D10: the negation/exclusion matrix is a named test set
// that must pass before ship).
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_parse.dart';

const _s = WaterServings(sipMl: 60, glassMl: 250, bottleMl: 500);

WaterParseResult? _p(String text) => parseWaterText(text, _s);

void _expectDrink(String text, int ml, AmountSource src, DrinkType type) {
  expect(
    _p(text),
    WaterParseResult(amountMl: ml, amountSource: src, drinkType: type),
    reason: text,
  );
}

void main() {
  group('D10 exclusion matrix — negations never count', () {
    const negations = [
      "didn't drink any water",
      'didnt drink water today',
      'did not drink water',
      "couldn't keep water down",
      'could not keep water down',
      "haven't had water since lunch",
      'have not had any water',
      'had no water today',
      'no water all morning',
      'no more coffee for me',
      'never drank the water',
      'forgot to drink water',
      'went all day without drinking water',
      "can't stomach water",
      'cannot drink coffee anymore',
      "don't like tea",
      "wasn't able to drink water",
      'unable to drink water',
      'skipped coffee',
      'nothing to drink but water',
      "didn't drink any water, felt dizzy",
      "Didn’t drink any water", // curly apostrophe
      "didn't get iv fluids",
    ];
    for (final text in negations) {
      test('negation: "$text"', () => expect(_p(text), isNull));
    }
  });

  group('D10 exclusion matrix — non-drink phrases never count', () {
    const nonDrinks = [
      'water retention is bad today',
      'had water retention in my ankles',
      'retaining water again',
      'watery eyes all day',
      'watered the plants',
      'watering the garden',
      'filled the hot water bottle',
      'had a hot water bottle on my back',
      'bought a new water bottle',
      'lost my water bottle',
      'have a water bottle in the car',
      'bought a 32 oz water bottle',
      'went to the water park',
      'paid the water bill',
      'took my water pill',
      'had milk thistle',
      'had a coffee shop meeting',
      'used baking soda',
      'water weight is up 2 lbs',
    ];
    for (final text in nonDrinks) {
      test('non-drink: "$text"', () => expect(_p(text), isNull));
    }
  });

  group('intent is not a drink (conservative addition)', () {
    const intents = [
      'need to drink more water',
      'I have to drink more water',
      'should drink more water',
      'going to have some tea later',
      'trying to drink 2 liters of water',
      'remember to drink water',
      "I'll drink water later",
      'had to pop a pill',
    ];
    for (final text in intents) {
      test('intent: "$text"', () => expect(_p(text), isNull));
    }
  });

  group('no verb, no amount, no serving → null', () {
    for (final text in [
      'water',
      'coffee',
      'thinking about juice',
      'the tea was cold',
      'water everywhere after the storm',
    ]) {
      test('bare mention: "$text"', () => expect(_p(text), isNull));
    }
    test('empty / whitespace', () {
      expect(_p(''), isNull);
      expect(_p('   '), isNull);
    });
    test('no liquid at all', () {
      expect(_p('slept badly, headache at 3'), isNull);
      expect(_p('ran 5 miles'), isNull);
      expect(_p('took 500 mg magnesium'), isNull);
    });
  });

  group('stated amounts in every unit (source stated)', () {
    test('oz', () {
      _expectDrink(
        'drank 16 oz of water',
        473,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink('16oz water', 473, AmountSource.stated, DrinkType.water);
      _expectDrink(
        'had 8 ounces of water',
        237,
        AmountSource.stated,
        DrinkType.water,
      );
    });
    test('fl oz', () {
      _expectDrink(
        'drank 12 fl oz of water',
        355,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        '12 fl. oz water',
        355,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'drank 10 fluid ounces of juice',
        296,
        AmountSource.stated,
        DrinkType.juiceSoda,
      );
    });
    test('ml', () {
      _expectDrink('water 500 ml', 500, AmountSource.stated, DrinkType.water);
      _expectDrink('500ml of water', 500, AmountSource.stated, DrinkType.water);
      _expectDrink(
        'had 330 milliliters of soda',
        330,
        AmountSource.stated,
        DrinkType.juiceSoda,
      );
    });
    test('L / liters', () {
      _expectDrink(
        'drank 1.5 L of water',
        1500,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'drank 1.5l water',
        1500,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'drank 2 liters of water',
        2000,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'had a liter of water',
        1000,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'drank half a liter of water',
        500,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'drank 1,5 litres of water',
        1500,
        AmountSource.stated,
        DrinkType.water,
      );
    });
    test('cups as a measurement (236.6 ml)', () {
      _expectDrink(
        'had 2 cups of coffee',
        473,
        AmountSource.stated,
        DrinkType.coffeeTea,
      );
      _expectDrink(
        'drank 3 cups of water',
        710,
        AmountSource.stated,
        DrinkType.water,
      );
    });
    test('explicit amount wins over a serving word', () {
      _expectDrink(
        'drank a 750 ml bottle of water',
        750,
        AmountSource.stated,
        DrinkType.water,
      );
      _expectDrink(
        'finished my 32 oz water bottle',
        946,
        AmountSource.stated,
        DrinkType.water,
      );
    });
    test('amount out of range (0, 5000] → null', () {
      expect(_p('drank 6 liters of water'), isNull);
      expect(_p('drank 0 ml of water'), isNull);
      expect(_p('drank 200 oz of water'), isNull);
    });
  });

  group('servings (source serving)', () {
    test('glass', () {
      _expectDrink(
        'drank a glass of water',
        250,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        'had a big glass of cold water',
        250,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        'two glasses of water',
        500,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        '2 glasses of milk',
        500,
        AmountSource.serving,
        DrinkType.milk,
      );
    });
    test('bottle', () {
      _expectDrink(
        'drank a bottle of water',
        500,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        'finished my water bottle',
        500,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        'chugged two water bottles',
        1000,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        'a bottle of gatorade',
        500,
        AmountSource.serving,
        DrinkType.electrolyte,
      );
    });
    test('sip', () {
      _expectDrink('a sip of water', 60, AmountSource.serving, DrinkType.water);
      _expectDrink(
        'took a few sips of juice',
        60,
        AmountSource.serving,
        DrinkType.juiceSoda,
      );
    });
    test('"a cup of" → 240 ml serving', () {
      _expectDrink(
        'had a cup of coffee',
        240,
        AmountSource.serving,
        DrinkType.coffeeTea,
      );
      _expectDrink(
        'a cup of tea',
        240,
        AmountSource.serving,
        DrinkType.coffeeTea,
      );
    });
    test('servings follow the user configuration', () {
      const big = WaterServings(sipMl: 30, glassMl: 400, bottleMl: 1000);
      expect(parseWaterText('drank a glass of water', big)?.amountMl, 400);
      expect(parseWaterText('drank a bottle of water', big)?.amountMl, 1000);
      expect(parseWaterText('a sip of water', big)?.amountMl, 30);
    });
    test('glass of water from a water bottle counts the glass', () {
      _expectDrink(
        'drank a glass of water from my water bottle',
        250,
        AmountSource.serving,
        DrinkType.water,
      );
    });
  });

  group('assumed (verb + noun only → one Glass, D1)', () {
    test('verbs within 4 words', () {
      for (final text in [
        'drank water',
        'had some water',
        'drinking water',
        'sipped water',
        'chugged water',
        'downed some cold water',
        'guzzled water after the walk',
        'had water with my pills',
        'had my morning coffee',
      ]) {
        final r = _p(text);
        expect(r, isNotNull, reason: text);
        expect(r!.amountMl, 250, reason: text);
        expect(r.amountSource, AmountSource.assumed, reason: text);
      }
    });
    test('verb more than 4 words before the noun does not qualify', () {
      expect(_p('had a really long and tiring day by the water'), isNull);
    });
  });

  group('drink types (D6)', () {
    final cases = {
      'drank water': DrinkType.water,
      'had electrolytes': DrinkType.electrolyte,
      'drank an electrolyte drink': DrinkType.electrolyte,
      'had a gatorade': DrinkType.electrolyte,
      'drank powerade': DrinkType.electrolyte,
      'had pedialyte': DrinkType.electrolyte,
      'drank a liquid iv': DrinkType.electrolyte,
      'had coffee': DrinkType.coffeeTea,
      'drank tea': DrinkType.coffeeTea,
      'had orange juice': DrinkType.juiceSoda,
      'drank a soda': DrinkType.juiceSoda,
      'had a pop': DrinkType.juiceSoda,
      'drank milk': DrinkType.milk,
      'had a smoothie': DrinkType.other,
      'drank a protein shake': DrinkType.other,
      'had bone broth': DrinkType.other,
    };
    cases.forEach((text, type) {
      test('"$text" → ${type.name}', () {
        expect(_p(text)?.drinkType, type, reason: text);
      });
    });
  });

  group('IV fluids (SPEC §2) — recorded, typed ivFluids', () {
    test('phrases', () {
      expect(_p('got iv fluids at the clinic')?.drinkType, DrinkType.ivFluids);
      expect(_p('IV hydration today')?.drinkType, DrinkType.ivFluids);
      expect(_p('saline infusion this morning')?.drinkType, DrinkType.ivFluids);
      expect(_p('1 liter iv saline')?.drinkType, DrinkType.ivFluids);
    });
    test('IV amount stated when given', () {
      _expectDrink(
        'had 1 L iv fluids',
        1000,
        AmountSource.stated,
        DrinkType.ivFluids,
      );
    });
    test('liquid iv is an electrolyte, not IV', () {
      expect(_p('had a liquid iv')?.drinkType, DrinkType.electrolyte);
    });
  });

  group('clauses: a negation governs only its own clause', () {
    test('negated first clause, real drink in the second', () {
      _expectDrink(
        "didn't sleep well, drank a glass of water",
        250,
        AmountSource.serving,
        DrinkType.water,
      );
      _expectDrink(
        "didn't drink coffee but had a glass of water",
        250,
        AmountSource.serving,
        DrinkType.water,
      );
    });
    test('drink first, negation later → first drink', () {
      _expectDrink(
        "drank a glass of water. didn't eat lunch",
        250,
        AmountSource.serving,
        DrinkType.water,
      );
    });
    test('one derived drink per entry: the first qualified mention', () {
      _expectDrink(
        'had coffee and a glass of water',
        250,
        AmountSource.assumed,
        DrinkType.coffeeTea,
      );
    });
  });

  group('Dex fix round — parser majors', () {
    test('M4: a negated drink verb negates every item in its "and"-list', () {
      expect(_p("I didn't drink a glass of water and a cup of tea"), isNull);
      expect(_p("didn't drink water and juice"), isNull);
      // …but a real boundary ends the negation's scope.
      _expectDrink(
        "didn't drink coffee but had a glass of water",
        250,
        AmountSource.serving,
        DrinkType.water,
      );
    });

    test('M5: the hot water bottle exclusion survives normalization', () {
      expect(_p('finished filling the hot water bottle'), isNull);
      expect(_p('finished the hot water bottle'), isNull);
    });

    test('M5: a negated IV mention derives nothing', () {
      expect(_p('no IV fluids'), isNull);
      expect(_p('no iv fluids today'), isNull);
    });

    test('M6: bare "some water" counts one assumed Glass (D1)', () {
      _expectDrink('some water', 250, AmountSource.assumed, DrinkType.water);
      _expectDrink(
        'some cold water',
        250,
        AmountSource.assumed,
        DrinkType.water,
      );
    });

    test('M7: a leading-minus amount derives nothing (not +500)', () {
      expect(_p('drank -500 ml of water'), isNull);
      expect(_p('drank - 500 ml of water'), isNull);
    });

    test('M8: a serving wins over an unrelated trailing volume', () {
      _expectDrink(
        'drank a glass of water for a 2 L urine collection',
        250,
        AmountSource.serving,
        DrinkType.water,
      );
    });
  });
}
