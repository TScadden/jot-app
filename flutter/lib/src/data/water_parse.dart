/// Water / Liquid Intake — the log-text parser (SPEC "Parser grammar").
///
/// PURE: no I/O, no store access, no clock. Input is the entry text as
/// the log shows it plus the user's servings; output is null or one
/// derived drink.
///
/// D10 — parser safety is a correctness gate: false positives are the
/// feature's #1 risk, so every ambiguity resolves to "no drink".
///
/// Evaluation (SPEC order, first hit wins), per clause:
/// 1. Exclusions → the clause yields nothing: a negation or an
///    intent ("need to drink…") in the same clause as a liquid
///    mention; non-drink phrases ("water retention", "watery",
///    "water bill", …) are blanked out before liquids are looked for.
/// 2. IV → recorded as [DrinkType.ivFluids] (excluded from the goal).
/// 3. Liquid mention, qualified by a drinking verb within 4 words
///    before it, an adjacent explicit amount, or a serving phrase.
/// 4. Amount: explicit number+unit (stated) > serving word (serving)
///    > one Glass (assumed). Outside (0, 5000] ml → null.
/// 5. Type by noun.
/// 6. One derived drink per log entry (the first qualified mention).
///
/// Clauses split on sentence punctuation, ", ", and the joiners
/// "and" / "but" / "then" / "while", so a negation governs only its own clause
/// ("didn't sleep, drank a glass of water" still counts the glass).
library;

import 'package:tabs_lab/src/data/water_models.dart';

/// One derived drink.
class WaterParseResult {
  final int amountMl;
  final AmountSource amountSource;
  final DrinkType drinkType;

  const WaterParseResult({
    required this.amountMl,
    required this.amountSource,
    required this.drinkType,
  });

  @override
  bool operator ==(Object other) =>
      other is WaterParseResult &&
      other.amountMl == amountMl &&
      other.amountSource == amountSource &&
      other.drinkType == drinkType;

  @override
  int get hashCode => Object.hash(amountMl, amountSource, drinkType);

  @override
  String toString() =>
      'WaterParseResult($amountMl ml, ${amountSource.name}, ${drinkType.name})';
}

// ── Vocabulary ────────────────────────────────────────────────────

/// Liquid nouns → type (SPEC §3 + §5). Multi-word nouns are joined
/// with '_' during normalization.
const Map<String, DrinkType> _liquidTypes = {
  'water': DrinkType.water,
  'water_bottle': DrinkType.water,
  'electrolyte': DrinkType.electrolyte,
  'electrolytes': DrinkType.electrolyte,
  'gatorade': DrinkType.electrolyte,
  'powerade': DrinkType.electrolyte,
  'pedialyte': DrinkType.electrolyte,
  'liquid_iv': DrinkType.electrolyte,
  'coffee': DrinkType.coffeeTea,
  'tea': DrinkType.coffeeTea,
  'juice': DrinkType.juiceSoda,
  'soda': DrinkType.juiceSoda,
  'pop': DrinkType.juiceSoda,
  'milk': DrinkType.milk,
  'smoothie': DrinkType.other,
  'smoothies': DrinkType.other,
  'protein_shake': DrinkType.other,
  'broth': DrinkType.other,
};

/// Drinking verbs (SPEC §3).
const Set<String> _drinkVerbs = {
  'drank',
  'drink',
  'drinking',
  'had',
  'have',
  'having',
  'sipped',
  'finished',
  'downed',
  'chugged',
  'guzzled',
};

/// Possession-ambiguous verbs: "have a water bottle" is an object, not
/// a drink. These never qualify the bare "water bottle" compound.
const Set<String> _weakVerbs = {'had', 'have', 'having'};

/// Non-drink phrases (SPEC §1 + conservative additions). Matched on
/// the normalized clause and blanked before liquids are looked for.
final List<RegExp> _nonDrinkPhrases = [
  RegExp(r'\bhot water bottles?\b'),
  // Dex fix round M5: normalization joins "water bottle" to
  // water_bottle BEFORE this list runs, so the exclusion must also
  // match the normalized form or it never fires.
  RegExp(r'\bhot water_bottle\b'),
  RegExp(r'\bwater retention\b'),
  RegExp(r'\bretaining water\b'),
  RegExp(r'\bholding (?:onto |on to )?water\b'),
  RegExp(r'\bwater weight\b'),
  RegExp(r'\bwater(?:y|ed|ing)\b'),
  RegExp(r'\bwater parks?\b'),
  RegExp(r'\bwater bills?\b'),
  RegExp(r'\bwater pills?\b'),
  RegExp(r'\bwater aerobics\b'),
  RegExp(r'\bwater heaters?\b'),
  RegExp(r'\bwater damage\b'),
  RegExp(r'\bmilk thistle\b'),
  RegExp(r'\bmilk of magnesia\b'),
  RegExp(r'\bbaking soda\b'),
  RegExp(r'\bpop[- ]?tarts?\b'),
  RegExp(r'\btea tree\b'),
  RegExp(r'\b(?:green )?tea extract\b'),
  RegExp(r'\bcoffee (?:shops?|house|table|grounds)\b'),
];

/// Negations (SPEC §1 + conservative additions). Any of these in a
/// clause that mentions a liquid voids the clause.
final RegExp _negation = RegExp(
  r"\b(?:did ?n'?t|did not|could ?n'?t|could not|can'?t|cannot|can not|"
  r"have ?n'?t|have not|has ?n'?t|has not|had ?n'?t|had not|do ?n'?t|"
  r"does ?n'?t|does not|do not|wo ?n'?t|will not|was ?n'?t able|"
  r"were ?n'?t able|unable to|not able to|never|forgot to|without|"
  r"had no|have no|skipped|nothing to drink|not drink|not drinking)\b",
);

/// "no water", "no more coffee", "no juice": a bare "no" directly
/// before a liquid noun.
final RegExp _noLiquid = RegExp(
  r'\bno (?:more )?(?:[a-z_]+ )?(?:'
  'water|water_bottle|electrolytes?|gatorade|powerade|pedialyte|liquid_iv|'
  r'iv_fluids|coffee|tea|juice|soda|pop|milk|smoothies?|protein_shake|broth)\b',
);

/// A stated-but-invalid amount: a leading minus on a number+unit
/// ("drank -500 ml of water"). Dex fix round M7: tokenization strips
/// the sign, so this is matched on the clause text as written; a hit
/// makes the mention derive nothing (never +500, never an assumed
/// glass in its place).
final RegExp _negativeAmount = RegExp(
  r'-\s*\d+(?:[.,]\d+)?\s*'
  r'(?:ml|mls|milliliters?|millilitres?|floz|fl\.? ?oz|ounces?|oz|l|'
  r'liters?|litres?|cups?)\b',
);

/// Intent / obligation (conservative addition): "need to drink more
/// water" is a plan, not a drink.
final RegExp _intent = RegExp(
  r"\b(?:need to|needs to|needed to|have to|has to|had to|should|"
  r"shoulda|must|want to|wanted to|going to|gonna|try to|trying to|"
  r"plan to|planning to|remember to|supposed to|i'll|will drink|"
  r"would like to|meant to|ought to)\b",
);

/// IV phrases (SPEC §2) — after multi-word joining.
const Set<String> _ivTokens = {'iv_fluids'};

const Map<String, num> _numberWords = {
  'a': 1,
  'an': 1,
  'one': 1,
  'two': 2,
  'three': 3,
  'four': 4,
  'five': 5,
  'six': 6,
  'seven': 7,
  'eight': 8,
  'nine': 9,
  'ten': 10,
  'eleven': 11,
  'twelve': 12,
  'half': 0.5,
  'couple': 2,
};

/// Volume units → ml per unit. 'cup' here is the measurement
/// (236.6 ml, SPEC §4) — "a cup of" is the serving form (240 ml).
const Map<String, double> _unitMl = {
  'oz': kMlPerFlOz,
  'ounce': kMlPerFlOz,
  'ounces': kMlPerFlOz,
  'floz': kMlPerFlOz,
  'ml': 1,
  'mls': 1,
  'milliliter': 1,
  'milliliters': 1,
  'millilitre': 1,
  'millilitres': 1,
  'l': 1000,
  'liter': 1000,
  'liters': 1000,
  'litre': 1000,
  'litres': 1000,
  'cup': 236.6,
  'cups': 236.6,
};

/// Serving words.
const Set<String> _servingWords = {
  'glass',
  'glasses',
  'bottle',
  'bottles',
  'sip',
  'sips',
  'cup',
  'cups',
};

/// Words that "pop" is a verb before ("had to pop a pill").
const Set<String> _popVerbContext = {
  'a',
  'an',
  'my',
  'the',
  'some',
  'it',
  'in',
  'up',
  'out',
  'over',
  'by',
  'pill',
  'pills',
  'open',
  'off',
};

// ── Normalization ─────────────────────────────────────────────────

String _normalize(String text) {
  var s = text.toLowerCase().replaceAll(RegExp('[‘’`´]'), "'");
  // Split glued number+unit ("16oz", "1.5l", "500ml").
  s = s.replaceAllMapped(
    RegExp(r'(\d)(fl\.? ?oz|oz|ml|mls|l|liters?|litres?|cups?)\b'),
    (m) => '${m[1]} ${m[2]}',
  );
  // Multi-word units / nouns → single tokens.
  final joins = <RegExp, String>{
    RegExp(r'\bfl\.? ?oz\b'): 'floz',
    RegExp(r'\bfluid ounces?\b'): 'floz',
    RegExp(r'\bliquid[- ]i\.?v\.?\b'): 'liquid_iv',
    RegExp(r'\bi\.?v\.? (?:fluids?|hydration|saline|drip|bag)\b'): 'iv_fluids',
    RegExp(r'\bsaline (?:infusion|iv|drip)\b'): 'iv_fluids',
    RegExp(r'\bprotein shakes?\b'): 'protein_shake',
    RegExp(r'\bwater bottles?\b'): 'water_bottle',
  };
  for (final e in joins.entries) {
    s = s.replaceAll(e.key, e.value);
  }
  return s;
}

/// Clause split: sentence punctuation (a '.' only when not inside a
/// number), ", ", and the joiners and / but / then / while / though.
final RegExp _clauseSplit = RegExp(
  r"[;!?\n]+|\.(?!\d)|,\s+|\s+(?:and|but|then|while|although|though)\s+",
);

List<String> _tokens(String clause) => clause
    .replaceAll(RegExp(r"[^a-z0-9_.,' ]"), ' ')
    .split(RegExp(r'\s+'))
    .map((t) => t.replaceAll(RegExp(r"^[.,']+|[.,']+$"), ''))
    .where((t) => t.isNotEmpty)
    .toList();

num? _numberValue(String token) {
  final w = _numberWords[token];
  if (w != null) return w;
  return num.tryParse(token.replaceAll(',', '.'));
}

class _Amount {
  final int start; // index of the number token
  final int end; // index of the unit token
  final double ml;
  const _Amount(this.start, this.end, this.ml);
}

/// Explicit number+unit amounts in [t]. "a"/"an" + "cup" is the
/// serving form, not a measurement, and is skipped here.
List<_Amount> _amounts(List<String> t) {
  final out = <_Amount>[];
  for (var i = 0; i < t.length; i++) {
    var n = _numberValue(t[i]);
    if (n == null) continue;
    var unitIdx = i + 1;
    // "half a liter", "half a cup".
    if (t[i] == 'half' && unitIdx < t.length && t[unitIdx] == 'a') {
      unitIdx++;
    }
    // "a half liter" / "one and a half" are out of scope; "a couple
    // of cups" → skip "of".
    if (t[i] == 'couple' && unitIdx < t.length && t[unitIdx] == 'of') {
      unitIdx++;
    }
    if (unitIdx >= t.length) continue;
    final unit = t[unitIdx];
    final perUnit = _unitMl[unit];
    if (perUnit == null) continue;
    final isCup = unit == 'cup' || unit == 'cups';
    if (isCup && (t[i] == 'a' || t[i] == 'an')) continue; // serving form
    out.add(_Amount(i, unitIdx, n * perUnit));
  }
  return out;
}

bool _isLiquidAt(List<String> t, int i) {
  final tok = t[i];
  if (!_liquidTypes.containsKey(tok)) return false;
  if (tok == 'pop' && i + 1 < t.length && _popVerbContext.contains(t[i + 1])) {
    return false;
  }
  return true;
}

/// Index of a drinking verb within 4 words before [li], or -1.
int _verbBefore(List<String> t, int li, {bool strongOnly = false}) {
  for (var v = li - 1; v >= 0 && li - v <= 4; v--) {
    if (_drinkVerbs.contains(t[v]) &&
        !(strongOnly && _weakVerbs.contains(t[v]))) {
      return v;
    }
  }
  return -1;
}

/// An explicit amount adjacent to the liquid at [li]: the amount ends
/// at most 3 words before it ("16 oz of cold water") or starts
/// immediately after it ("water 500 ml"). A later start is not tied
/// to the mention — "water for a 2 L urine collection" puts a purpose
/// clause's volume two words after "water" (Dex fix round M8).
_Amount? _adjacentAmount(List<_Amount> amounts, int li) {
  for (final a in amounts) {
    final before = li - a.end;
    final after = a.start - li;
    if ((before >= 1 && before <= 3) || after == 1) return a;
  }
  return null;
}

/// A serving phrase governing the liquid at [li]: `[qty] [adj]`
/// `glass|bottle|sip|cup of [adj] [adj] LIQUID`. Returns the ml.
int? _servingFor(List<String> t, int li, WaterServings s) {
  for (var w = li - 2; w >= 0 && li - w <= 4; w--) {
    if (!_servingWords.contains(t[w])) continue;
    if (w + 1 >= t.length || t[w + 1] != 'of') continue;
    num qty = 1;
    for (var q = w - 1; q >= 0 && w - q <= 2; q--) {
      final n = _numberValue(t[q]);
      if (n != null) {
        qty = n;
        break;
      }
    }
    final per = switch (t[w]) {
      'glass' || 'glasses' => s.glassMl,
      'bottle' || 'bottles' => s.bottleMl,
      'sip' || 'sips' => s.sipMl,
      _ => 240, // "a cup of" — 240 ml serving (SPEC §4)
    };
    return (qty * per).round();
  }
  return null;
}

/// Quantity before a "water_bottle" compound ("two water bottles").
num _compoundQty(List<String> t, int li) {
  for (var q = li - 1; q >= 0 && li - q <= 2; q--) {
    final n = _numberValue(t[q]);
    if (n != null) return n;
  }
  return 1;
}

WaterParseResult? _result(double ml, AmountSource src, DrinkType type) {
  final rounded = ml.round();
  if (rounded <= 0 || rounded > kMaxDrinkMl) return null;
  return WaterParseResult(
    amountMl: rounded,
    amountSource: src,
    drinkType: type,
  );
}

/// Sentinel: a clause produced an out-of-range amount — the entry
/// yields null (SPEC §4 "outside → null").
const _outOfRange = Object();

/// Parses one clause. Returns a [WaterParseResult], null (nothing
/// here), or [_outOfRange].
/// Whether [clause] (normalized, as written) carries a negation —
/// the same §1 check _parseClause applies. Used by the clause-split
/// driver to carry a negation across an "and"-joined list (M4).
bool _clauseNegated(String clause) {
  var c = clause;
  for (final re in _nonDrinkPhrases) {
    c = c.replaceAll(re, ' ');
  }
  final joined = _tokens(c).join(' ');
  return _negation.hasMatch(joined) || _noLiquid.hasMatch(joined);
}

Object? _parseClause(String clause, WaterServings servings) {
  // M7: a negative stated amount voids the mention outright.
  if (_negativeAmount.hasMatch(clause)) return _outOfRange;
  var c = clause;
  for (final re in _nonDrinkPhrases) {
    c = c.replaceAll(re, ' ');
  }
  final t = _tokens(c);
  if (t.isEmpty) return null;
  final hasIv = t.any(_ivTokens.contains);
  final hasLiquid = [for (var i = 0; i < t.length; i++) i]
      .any((i) => _isLiquidAt(t, i));
  if (!hasIv && !hasLiquid) return null;
  // §1 exclusions: negation / intent in the same clause.
  final joined = t.join(' ');
  if (_negation.hasMatch(joined) || _noLiquid.hasMatch(joined)) return null;
  if (_intent.hasMatch(joined)) return null;

  final amounts = _amounts(t);

  // §2 IV.
  if (hasIv) {
    final ivIdx = t.indexWhere(_ivTokens.contains);
    final a =
        _adjacentAmount(amounts, ivIdx) ??
        (amounts.isNotEmpty ? amounts.first : null);
    final r = a != null
        ? _result(a.ml, AmountSource.stated, DrinkType.ivFluids)
        : _result(
            servings.glassMl.toDouble(),
            AmountSource.assumed,
            DrinkType.ivFluids,
          );
    return r ?? _outOfRange;
  }

  // §3 liquid mention (first qualified mention wins).
  for (var i = 0; i < t.length; i++) {
    if (!_isLiquidAt(t, i)) continue;
    final type = _liquidTypes[t[i]]!;
    final adjacent = _adjacentAmount(amounts, i);
    final serving = _servingFor(t, i, servings);

    if (t[i] == 'water_bottle') {
      // A water bottle is an object unless a real drinking verb
      // governs it ("finished my water bottle"); "have/had a water
      // bottle" and "bought a 32 oz water bottle" never count.
      if (_verbBefore(t, i, strongOnly: true) < 0) continue;
      if (adjacent != null) {
        return _result(adjacent.ml, AmountSource.stated, type) ?? _outOfRange;
      }
      if (serving != null) {
        return _result(serving.toDouble(), AmountSource.serving, type) ??
            _outOfRange;
      }
      final qty = _compoundQty(t, i);
      return _result(
            qty * servings.bottleMl.toDouble(),
            AmountSource.serving,
            type,
          ) ??
          _outOfRange;
    }

    final verb = _verbBefore(t, i);
    if (verb < 0 && adjacent == null && serving == null) {
      // D1 (Dex fix round M6): a bare "some water" — "some" directly
      // governing the liquid — counts one assumed Glass even with no
      // verb, exactly like "drank water".
      final someGoverns =
          (i >= 1 && t[i - 1] == 'some') || (i >= 2 && t[i - 2] == 'some');
      if (!someGoverns) continue;
      return _result(servings.glassMl.toDouble(), AmountSource.assumed, type) ??
          _outOfRange;
    }

    // §4 amount: an explicit amount counts only when it is tied to
    // this mention (adjacent). A volume elsewhere in the clause —
    // e.g. inside a trailing purpose clause ("…for a 2 L urine
    // collection", Dex fix round M8) — never overrides a serving
    // and never becomes the drink's amount.
    final explicit = adjacent;
    if (explicit != null) {
      return _result(explicit.ml, AmountSource.stated, type) ?? _outOfRange;
    }
    if (serving != null) {
      return _result(serving.toDouble(), AmountSource.serving, type) ??
          _outOfRange;
    }
    return _result(servings.glassMl.toDouble(), AmountSource.assumed, type) ??
        _outOfRange;
  }
  return null;
}

/// Splits [s] into clauses, remembering for each clause whether it
/// was joined to the previous one by "and" (vs. sentence punctuation,
/// a comma, or a contrast/sequence joiner like "but" / "then").
Iterable<({String text, bool andJoined})> _splitClauses(String s) sync* {
  var start = 0;
  var andJoined = false;
  for (final m in _clauseSplit.allMatches(s)) {
    yield (text: s.substring(start, m.start), andJoined: andJoined);
    andJoined = m.group(0)!.trim() == 'and';
    start = m.end;
  }
  yield (text: s.substring(start), andJoined: andJoined);
}

/// Parses [text] (the log entry text as the log shows it) into at most
/// one drink, or null. See the library doc for the grammar.
WaterParseResult? parseWaterText(String text, WaterServings servings) {
  if (text.trim().isEmpty) return null;
  final normalized = _normalize(text);
  // M4: a negated drink verb governs its whole "and"-list — "I didn't
  // drink a glass of water and a cup of tea" derives NOTHING. The
  // negation carries across "and"-joined fragments until a real
  // clause boundary (punctuation, comma, "but", "then", …) ends it.
  var negated = false;
  for (final clause in _splitClauses(normalized)) {
    if (!clause.andJoined) negated = false;
    if (negated) {
      negated = negated || _clauseNegated(clause.text);
      continue;
    }
    negated = _clauseNegated(clause.text);
    final r = _parseClause(clause.text, servings);
    if (identical(r, _outOfRange)) return null;
    if (r is WaterParseResult) return r;
  }
  return null;
}
