import 'common_conditions.dart';
import 'medlineplus_condition_index.dart';

/// Offline index. The existing Tabs names win when the same label is
/// available from more than one source. Search terms never leave the device.
class OnboardingConditionCatalog {
  OnboardingConditionCatalog._();

  static final Map<String, ({String label, Set<String> terms})> _index = _build();
  static final Set<String> _commonKeys =
      commonConditions.map(_normalize).toSet();

  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static Map<String, ({String label, Set<String> terms})> _build() {
    final index = <String, ({String label, Set<String> terms})>{};
    void add(String label, Iterable<String> aliases) {
      final key = _normalize(label);
      if (key.isEmpty) return;
      final record = index.putIfAbsent(key, () => (label: label, terms: {key}));
      record.terms.addAll(aliases.map(_normalize).where((term) => term.isNotEmpty));
    }

    for (final label in commonConditions) {
      add(label, const []);
    }
    for (final row in medlinePlusConditionIndex.trim().split('\n')) {
      final fields = row.trim().split('|');
      add(fields.first, fields.skip(1));
    }
    return index;
  }

  static int get size => _index.length;

  static List<String> search(String query, {int limit = 80}) {
    final key = _normalize(query);
    if (key.isEmpty) return commonConditions.take(20).toList(growable: false);
    return _rankedSearch(key, limit: limit);
  }

  /// The classic onboarding route keeps its existing common-condition list
  /// (including its unbounded empty-query browse), with the same relevance
  /// order as the expanded optional route.
  static List<String> searchCommon(String query) {
    final key = _normalize(query);
    if (key.isEmpty) return commonConditions;
    return _rankedSearch(key, limit: commonConditions.length, commonOnly: true);
  }

  static List<String> _rankedSearch(
    String key, {
    required int limit,
    bool commonOnly = false,
  }) {
    final words = key.split(' ');
    final ranked = <(String, int)>[];
    for (final item in _index.entries) {
      if (commonOnly && !_commonKeys.contains(item.key)) continue;
      final record = item.value;
      if (item.key == key) {
        ranked.add((record.label, 0));
      } else if (item.key.startsWith(key)) {
        ranked.add((record.label, 1));
      } else if (record.terms.contains(key)) {
        ranked.add((record.label, 2));
      } else if (record.terms.any((term) => term.startsWith(key))) {
        ranked.add((record.label, 3));
      } else if (record.terms.any((term) => words.every(term.contains))) {
        ranked.add((record.label, 4));
      }
    }
    ranked.sort((a, b) {
      final byRank = a.$2.compareTo(b.$2);
      return byRank != 0
          ? byRank
          : a.$1.toLowerCase().compareTo(b.$1.toLowerCase());
    });
    return ranked.take(limit).map((item) => item.$1).toList(growable: false);
  }

  static bool isExact(String query) {
    final key = _normalize(query);
    return _index.values.any((item) => item.terms.contains(key));
  }
}
