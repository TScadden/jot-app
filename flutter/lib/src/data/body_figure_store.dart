import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Which anatomical figure the Body screen shows.
enum BodyFigureVariant { male, female }

/// Resolves a free-text profile gender to a figure variant, or null
/// when it doesn't resolve. "female" is checked before "male"
/// because the word "female" contains "male".
BodyFigureVariant? figureVariantFromGender(String? gender) {
  final g = (gender ?? '').trim().toLowerCase();
  if (g.isEmpty) return null;
  if (g.contains('female') || g.contains('woman') || g == 'f') {
    return BodyFigureVariant.female;
  }
  if (g.contains('male') || g.contains('man') || g == 'm') {
    return BodyFigureVariant.male;
  }
  return null;
}

/// Terms in the profile/connection data that only one sex carries.
/// Kept deliberately narrow: a wrong guess puts the wrong body on
/// the screen, and the manual switch is always one tap away.
const _femaleSignals = <String>[
  'pregnan',
  'postpartum',
  'menstrua',
  'menopaus',
  'pcos',
  'polycystic ovar',
  'endometrios',
  'ovarian',
  'ovary',
  'uterus',
  'uterine',
  'fibroid',
  'cervix',
  'cervical cancer',
  'vulv',
  'vaginal',
  'hysterectom',
  'birth control',
  'contracepti',
  'mirena',
  'estradiol',
  'estrogen',
];

const _maleSignals = <String>[
  'prostat',
  'bph',
  'testicul',
  'testes',
  'erectile',
  'vasectom',
  'testosterone',
];

bool _hits(Iterable<String> text, List<String> terms) {
  for (final raw in text) {
    final t = raw.toLowerCase();
    for (final term in terms) {
      if (t.contains(term)) return true;
    }
  }
  return false;
}

/// Reads the sex off what the connected apps and the synced profile
/// already give us — the conditions list and the medications list —
/// for the users who never filled the gender field in. Returns null
/// when the data says nothing, or says both things at once: the
/// caller then falls through to the default.
BodyFigureVariant? figureVariantFromConnections({
  Iterable<String> conditions = const [],
  Iterable<String> medications = const [],
}) {
  final text = [...conditions, ...medications];
  if (text.isEmpty) return null;
  final female = _hits(text, _femaleSignals);
  final male = _hits(text, _maleSignals);
  if (female == male) return null; // nothing, or a contradiction
  return female ? BodyFigureVariant.female : BodyFigureVariant.male;
}

/// Figure resolution order (founder ruling, Nov 20, 2026; connection
/// signals added Dec 31, 2026):
/// 1. the manual switch on the Body screen (persisted override)
///    wins;
/// 2. the profile gender when it resolves;
/// 3. the sex the connected/synced data implies (conditions and
///    medications);
/// 4. when the app still cannot tell whether the user is a man or a
///    woman, the figure defaults to the MAN figure.
BodyFigureVariant resolveBodyFigure({
  BodyFigureVariant? override,
  String? profileGender,
  Iterable<String> conditions = const [],
  Iterable<String> medications = const [],
}) {
  if (override != null) return override;
  return figureVariantFromGender(profileGender) ??
      figureVariantFromConnections(
        conditions: conditions,
        medications: medications,
      ) ??
      BodyFigureVariant.male;
}

/// Persists the manual figure switch. Injectable storage following
/// the badge-store pattern so tests never touch the platform.
class BodyFigureStore {
  static const storageKey = 'body_figure_variant_v1';

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  BodyFigureStore({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) : _read = read ?? ((key) => const FlutterSecureStorage().read(key: key)),
       _write =
           write ??
           ((key, value) =>
               const FlutterSecureStorage().write(key: key, value: value));

  /// The persisted manual override, or null when never set (or when
  /// storage is unavailable — the caller then falls through to the
  /// profile/default resolution).
  Future<BodyFigureVariant?> loadOverride() async {
    try {
      final v = await _read(storageKey);
      if (v == 'female') return BodyFigureVariant.female;
      if (v == 'male') return BodyFigureVariant.male;
    } catch (_) {
      // Storage unavailable (e.g. widget tests) — no override.
    }
    return null;
  }

  Future<void> saveOverride(BodyFigureVariant variant) async {
    try {
      await _write(storageKey, variant.name);
    } catch (_) {
      // The switch still applies for this session; persistence is
      // best-effort and never blocks the screen.
    }
  }
}
