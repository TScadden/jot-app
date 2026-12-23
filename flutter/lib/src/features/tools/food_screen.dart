import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart'
    show BodyCondition, collectConditions;
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// One topic verdict inside a food check (verbatim port of native
/// `FoodTopicLevel`).
class FoodTopicLevel {
  final String topicName;
  final String level; // "High", "Medium", or "Low"
  final String reasoning;

  const FoodTopicLevel({
    required this.topicName,
    required this.level,
    required this.reasoning,
  });
}

/// What one food means for one condition the user has saved.
class FoodConditionVerdict {
  /// The condition as the user saved it, e.g. "MCAS".
  final String conditionName;

  /// "High", "Medium" or "Low" — how much of a problem this food is
  /// for that condition, not how much of a marker it contains.
  final String level;

  /// One sentence tying the food to that condition.
  final String reasoning;

  const FoodConditionVerdict({
    required this.conditionName,
    required this.level,
    required this.reasoning,
  });
}

/// One food's full verdict (port of native `FoodCheckResult`, plus
/// the per-condition layer added Dec 2026).
class FoodCheckResult {
  final String foodName;
  final List<FoodTopicLevel> levels;

  /// One entry per condition the check was run against. Empty for a
  /// food checked with no conditions saved, and for every food
  /// stored before this layer existed.
  final List<FoodConditionVerdict> conditionVerdicts;

  const FoodCheckResult({
    required this.foodName,
    required this.levels,
    this.conditionVerdicts = const [],
  });

  /// The conditions this food already has an answer for, lowercased.
  Set<String> get coveredConditions => {
        for (final v in conditionVerdicts) v.conditionName.toLowerCase(),
      };
}

/// Which of the five markers each condition cares about.
///
/// Keys are matched as substrings of the condition the user typed, so
/// "Suspected MCAS (2024)" still matches "mcas". This is the floor the
/// screen falls back to when the AI returns no per-condition verdict —
/// it is not a diagnosis, it is which markers to read first.
const Map<String, List<String>> foodConditionMarkers = {
  'mcas': ['Histamine', 'Inflammation'],
  'mast cell': ['Histamine', 'Inflammation'],
  'histamine': ['Histamine'],
  'pots': ['Sugar', 'Inflammation'],
  'dysautonomia': ['Sugar', 'Inflammation'],
  'ibs': ['FODMAP'],
  'sibo': ['FODMAP'],
  'crohn': ['FODMAP', 'Inflammation'],
  'colitis': ['FODMAP', 'Inflammation'],
  'celiac': ['FODMAP', 'Inflammation'],
  'kidney stone': ['Oxalate'],
  'oxalate': ['Oxalate'],
  'interstitial cystitis': ['Oxalate', 'Histamine'],
  'diabet': ['Sugar'],
  'insulin': ['Sugar'],
  'pcos': ['Sugar', 'Inflammation'],
  'arthritis': ['Inflammation'],
  'autoimmune': ['Inflammation'],
  'lupus': ['Inflammation'],
  'fibromyalgia': ['Inflammation'],
  'hashimoto': ['Inflammation'],
  'thyroiditis': ['Inflammation'],
  'eds': ['Histamine', 'Inflammation'],
  'ehlers': ['Histamine', 'Inflammation'],
  'long covid': ['Histamine', 'Inflammation'],
  'migraine': ['Histamine'],
  'eczema': ['Histamine', 'Inflammation'],
  'asthma': ['Histamine', 'Inflammation'],
  'gout': ['Sugar', 'Inflammation'],
};

/// The markers [condition] cares about, in [foodCoreTopics] order.
/// Empty when nothing is known about it — the screen then shows that
/// condition's AI verdict alone rather than guessing.
List<String> markersForCondition(String condition) {
  final needle = condition.toLowerCase();
  final hits = <String>{};
  for (final entry in foodConditionMarkers.entries) {
    if (needle.contains(entry.key)) hits.addAll(entry.value);
  }
  return [for (final t in foodCoreTopics) if (hits.contains(t)) t];
}

/// Every marker that matters across all of [conditions].
List<String> markersForConditions(List<String> conditions) {
  final hits = <String>{};
  for (final c in conditions) {
    hits.addAll(markersForCondition(c));
  }
  return [for (final t in foodCoreTopics) if (hits.contains(t)) t];
}

/// The five topics the AI must evaluate, verbatim from the native prompt.
/// The one-word answer a food gets, with the line under it.
class FoodVerdict {
  /// "High", "Medium" or "Low" — the worst canonical level found,
  /// and the colour the card is tinted with.
  final String level;

  /// The headline word: "Watch it" / "Go easy" / "Fine for you".
  final String label;

  /// The count line, e.g. "High in 2 of 5 markers".
  final String summary;

  const FoodVerdict(
      {required this.level, required this.label, required this.summary});
}

/// Reduces a food to one verdict.
///
/// With no conditions saved this is the plain marker reading: worst
/// level wins — any High → "Watch it", else any Medium → "Go easy",
/// else "Fine for you".
///
/// With conditions saved the question changes from "what is in this
/// food" to "what does this food do to me", so the verdict comes from
/// the food's per-condition answers when the AI gave them, and
/// otherwise from only the markers those conditions care about
/// ([markersForCondition]). A food that is high in a marker none of
/// the user's conditions care about no longer shouts at them.
///
/// Levels the AI returned outside High/Medium/Low are never counted as
/// Low (see [normalizeFoodLevel]) — a food with only unrecognized
/// levels gets a neutral verdict that says so instead of a false
/// all-clear.
FoodVerdict foodVerdict(FoodCheckResult result,
    {List<String> conditions = const []}) {
  final named = [
    for (final c in conditions)
      if (c.trim().isNotEmpty) c.trim(),
  ];
  if (named.isNotEmpty) {
    final byCondition = _conditionVerdict(result, named);
    if (byCondition != null) return byCondition;
  }
  return _markerVerdict(result.levels, 'markers');
}

/// The verdict from the condition layer, or null when this food has
/// nothing condition-specific to say and the plain marker reading
/// should stand.
FoodVerdict? _conditionVerdict(
    FoodCheckResult result, List<String> conditions) {
  // The AI's own per-condition answers, for the conditions saved now.
  final wanted = {for (final c in conditions) c.toLowerCase()};
  final answers = [
    for (final v in result.conditionVerdicts)
      if (wanted.contains(v.conditionName.toLowerCase())) v,
  ];
  if (answers.isNotEmpty) {
    for (final rank in ['High', 'Medium']) {
      final hit = answers.where((v) => v.level == rank).toList();
      if (hit.isEmpty) continue;
      final names = hit.map((v) => v.conditionName).join(' and ');
      return FoodVerdict(
        level: rank,
        label: rank == 'High' ? 'Watch it' : 'Go easy',
        summary: rank == 'High'
            ? 'A problem for your $names'
            : 'Worth watching with your $names',
      );
    }
    if (answers.every((v) => v.level == 'Low')) {
      return FoodVerdict(
        level: 'Low',
        label: 'Fine for you',
        summary: answers.length == 1
            ? 'Clear for your ${answers.first.conditionName}'
            : 'Clear for all ${answers.length} of your conditions',
      );
    }
    return null;
  }

  // No AI answer for this food: read only the markers the saved
  // conditions care about.
  final relevant = markersForConditions(conditions);
  if (relevant.isEmpty) return null;
  final levels = [
    for (final l in result.levels)
      if (relevant.contains(l.topicName)) l,
  ];
  if (levels.isEmpty) return null;
  return _markerVerdict(levels, 'the markers that matter for you');
}

/// Worst-level-wins over [levels]. [scope] names what was counted, so
/// the summary can say whether it read all five markers or only the
/// ones the user's conditions care about.
FoodVerdict _markerVerdict(List<FoodTopicLevel> levels, String scope) {
  final total = levels.length;
  final suffix = scope == 'markers' ? '$total markers' : '$total $scope';
  var high = 0, medium = 0, low = 0;
  for (final l in levels) {
    switch (l.level) {
      case 'High':
        high++;
      case 'Medium':
        medium++;
      case 'Low':
        low++;
    }
  }
  if (high > 0) {
    return FoodVerdict(
        level: 'High',
        label: 'Watch it',
        summary: 'High in $high of $suffix');
  }
  if (medium > 0) {
    return FoodVerdict(
        level: 'Medium',
        label: 'Go easy',
        summary: 'Medium in $medium of $suffix');
  }
  if (low == total && total > 0) {
    return FoodVerdict(
        level: 'Low',
        label: 'Fine for you',
        summary: scope == 'markers'
            ? 'Low across all $total markers'
            : 'Low across $scope');
  }
  return const FoodVerdict(
      level: 'Unrated',
      label: 'Unclear',
      summary: 'The check came back without a usable level');
}

const List<String> foodCoreTopics = [
  'Histamine',
  'Sugar',
  'FODMAP',
  'Inflammation',
  'Oxalate',
];

/// Split a raw search into distinct lowercase items on commas/newlines
/// (native Bug 4/3 fix).
List<String> splitFoodItems(String rawInput) {
  final seen = <String>{};
  final out = <String>[];
  for (final part in rawInput.split(RegExp(r'[,\n]'))) {
    final item = part.trim().toLowerCase();
    if (item.isNotEmpty && seen.add(item)) out.add(item);
  }
  return out;
}

/// The AI prompt the native `FoodViewModel.checkFoodLevels` builds —
/// five topics, strict JSON, no markdown. Kept byte-faithful to native.
String buildFoodPrompt(List<String> items,
    {List<String> conditions = const []}) {
  final missingListContext = items.join(', ');
  final named = conditions.where((c) => c.trim().isNotEmpty).toList();
  final conditionBlock = named.isEmpty
      ? ''
      : '''


This person has these diagnosed conditions: ${named.join(', ')}

For EACH food you MUST also add a "forYou" object, with one entry per
condition named above, keyed by the condition exactly as written:
- "level": MUST be exactly one of "High", "Medium", or "Low" — how much
  of a problem THIS FOOD is for THAT condition, not how much of any
  marker it contains.
- "reasoning": one sentence naming the mechanism for that condition.
Judge each condition on its own: a food can be fine for one and bad for
another. Never leave a named condition out of "forYou".

Example of the extra object, for conditions MCAS and POTS:
  "forYou": {
    "MCAS": { "level": "High", "reasoning": "A high-histamine food that can degranulate mast cells." },
    "POTS": { "level": "Low", "reasoning": "No meaningful blood-volume or blood-sugar swing from a standard serving." }
  }''';
  return '''
Analyze the following list of food items and evaluate their levels/concentrations of key health sensitivity markers:
Foods to analyze: $missingListContext

Evaluate each food against these exactly five topics:
1. "Histamine" (Histamine content or histamine-releasing potential)
2. "Sugar" (Sugar content or high Glycemic index load)
3. "FODMAP" (High FODMAP content that triggers bloating or IBS)
4. "Inflammation" (General inflammatory potential or immune triggers)
5. "Oxalate" (Oxalate concentrations triggering kidney or pain symptoms)

For each food and each topic, you MUST provide:
- "level": MUST be exactly one of "High", "Medium", or "Low".
- "reasoning": A very concise, maximum 1-sentence description explaining WHY.

You MUST respond with a valid JSON object matching the format below. Do NOT wrap in markdown, do NOT include anything but the raw JSON object.

JSON Format Example:
{
  "spinach": {
    "Histamine": { "level": "High", "reasoning": "Spinach is naturally rich in histamine and can trigger mast cell reactions." },
    "Sugar": { "level": "Low", "reasoning": "Extremely low glycemic load with negligible sugar." },
    "FODMAP": { "level": "Low", "reasoning": "Monash rated as low FODMAP and safe for IBS in standard servings." },
    "Inflammation": { "level": "Low", "reasoning": "Packed with anti-inflammatory antioxidants and flavonoids." },
    "Oxalate": { "level": "High", "reasoning": "Contains exceptionally high oxalate levels, which can irritate kidneys or tissues." }
  }
}$conditionBlock
'''.trim();
}

/// Strip markdown code fences (native `cleanJsonResponse`).
String cleanFoodJsonResponse(String raw) {
  var clean = raw.trim();
  if (clean.startsWith('```json')) {
    clean = clean.substring('```json'.length);
  } else if (clean.startsWith('```')) {
    clean = clean.substring('```'.length);
  }
  if (clean.endsWith('```')) {
    clean = clean.substring(0, clean.length - '```'.length);
  }
  return clean.trim();
}

/// Cut to the outermost `{...}` block (native `extractJsonBlock`).
String extractFoodJsonBlock(String raw) {
  final trimmed = raw.trim();
  final start = trimmed.indexOf('{');
  final end = trimmed.lastIndexOf('}');
  if (start != -1 && end != -1 && end > start) {
    return trimmed.substring(start, end + 1);
  }
  return trimmed;
}

/// Normalizes an AI level string to "High" / "Medium" / "Low" when
/// it is a recognized level, and otherwise preserves it.
///
/// Round 48 fix: the raw string used to pass through, so a
/// lowercase "high" from the AI rendered with the green (Low) badge
/// color while saying "high" — the badge switch is case-sensitive.
///
/// Juno F4 (fix round): the first version of this fix mapped ANY
/// unrecognized non-empty string to "Low" — silently downgrading an
/// unknown sensitivity result to the safest-looking badge. Native
/// (`FoodViewModel`) defaults to "Low" only when the level is
/// MISSING (`optString("level", "Low")` / a missing topic object)
/// and otherwise passes the string through untouched. So:
/// - missing / empty / whitespace-only → "Low" (native default);
/// - case / separator variants of High / Medium / Low canonicalize;
/// - common synonyms canonicalize: mild / very low → "Low",
///   moderate → "Medium", very high / severe → "High";
/// - any other non-empty string passes through verbatim (trimmed),
///   exactly like native — never silently downgraded to "Low".
String normalizeFoodLevel(dynamic raw) {
  final original = raw?.toString().trim() ?? '';
  if (original.isEmpty) return 'Low';
  // Match key: lowercased, with runs of spaces / hyphens /
  // underscores collapsed, so "VERY  HIGH" and "very-high" match.
  final key =
      original.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), ' ').trim();
  switch (key) {
    case 'high':
    case 'very high':
    case 'severe':
      return 'High';
    case 'medium':
    case 'moderate':
      return 'Medium';
    case 'low':
    case 'very low':
    case 'mild':
      return 'Low';
  }
  return original;
}

/// Parse the AI's raw text into [FoodCheckResult]s.
///
/// Defaults per native: a missing topic falls back to level "Low" and
/// reasoning "No details available.". Throws [FormatException] when the
/// text cannot be parsed at all — callers turn that into the visible AI
/// error, never into fake results.
List<FoodCheckResult> parseFoodAiResponse(String raw) {
  final block = extractFoodJsonBlock(cleanFoodJsonResponse(raw));
  final decoded = jsonDecode(block);
  if (decoded is! Map<String, dynamic> || decoded.isEmpty) {
    throw const FormatException('Empty food AI result');
  }
  final out = <FoodCheckResult>[];
  for (final entry in decoded.entries) {
    final foodKey = entry.key.toString().trim().toLowerCase();
    if (foodKey.isEmpty) continue;
    final foodObj =
        entry.value is Map<String, dynamic> ? entry.value as Map : null;
    final levels = <FoodTopicLevel>[];
    for (final topic in foodCoreTopics) {
      final topicValue = foodObj?[topic];
      final levelObj = topicValue is Map ? topicValue : null;
      levels.add(FoodTopicLevel(
        topicName: topic,
        level: normalizeFoodLevel(levelObj?['level']),
        reasoning: levelObj?['reasoning']?.toString() ??
            'No details available.',
      ));
    }
    // The per-condition layer. A food is still a valid result
    // without it: the AI can omit it, and a check run with no saved
    // conditions never asks for it.
    final forYou = foodObj?['forYou'];
    final verdicts = <FoodConditionVerdict>[];
    if (forYou is Map) {
      for (final e in forYou.entries) {
        final name = e.key.toString().trim();
        if (name.isEmpty) continue;
        final obj = e.value is Map ? e.value as Map : null;
        if (obj == null) continue;
        verdicts.add(FoodConditionVerdict(
          conditionName: name,
          level: normalizeFoodLevel(obj['level']),
          reasoning:
              obj['reasoning']?.toString() ?? 'No details available.',
        ));
      }
    }
    out.add(FoodCheckResult(
        foodName: foodKey, levels: levels, conditionVerdicts: verdicts));
  }
  if (out.isEmpty) throw const FormatException('Empty food AI result');
  return out;
}

// ── Encyclopedia persistence (native FoodViewModel preferences) ─────
//
// Native persists the checked-food encyclopedia in preferences
// (`foodCheckerHistory`) in this exact JSON shape:
//   {"spinach": {"foodName": "spinach", "levels": [
//      {"topicName": "Histamine", "level": "High", "reasoning": "…"}]}}
// Round 18 kept it session-memory only, so every app restart lost
// the history and re-billed the AI for already-checked foods. Round
// 48 persists it in secure storage (the app's standard local store),
// in the native shape. Last-query results are NOT restored on open —
// native clears them in its init, and this screen starts empty too.

/// Encodes the encyclopedia to the native persisted JSON shape.
String encodeFoodEncyclopedia(Map<String, FoodCheckResult> encyclopedia) {
  final mainObj = <String, dynamic>{};
  encyclopedia.forEach((foodKey, result) {
    mainObj[foodKey] = {
      'foodName': result.foodName,
      'levels': [
        for (final lvl in result.levels)
          {
            'topicName': lvl.topicName,
            'level': lvl.level,
            'reasoning': lvl.reasoning,
          },
      ],
      // Added Dec 2026 alongside the native keys, so a store written
      // by this version still decodes on an older one.
      if (result.conditionVerdicts.isNotEmpty)
        'conditions': [
          for (final v in result.conditionVerdicts)
            {
              'conditionName': v.conditionName,
              'level': v.level,
              'reasoning': v.reasoning,
            },
        ],
    };
  });
  return jsonEncode(mainObj);
}

/// Decodes the persisted encyclopedia (port of native
/// `parseEncyclopediaJson`). Blank / "{}" / malformed → empty map.
/// Never throws.
Map<String, FoodCheckResult> decodeFoodEncyclopedia(String? json) {
  if (json == null || json.trim().isEmpty || json.trim() == '{}') {
    return {};
  }
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map) return {};
    final out = <String, FoodCheckResult>{};
    decoded.forEach((key, value) {
      if (value is! Map) return;
      final levelsRaw = value['levels'];
      if (levelsRaw is! List) return;
      final levels = <FoodTopicLevel>[];
      for (final lvl in levelsRaw) {
        if (lvl is! Map) continue;
        levels.add(FoodTopicLevel(
          topicName: '${lvl['topicName'] ?? ''}',
          level: normalizeFoodLevel(lvl['level']),
          reasoning: '${lvl['reasoning'] ?? ''}',
        ));
      }
      final verdicts = <FoodConditionVerdict>[];
      final conditionsRaw = value['conditions'];
      if (conditionsRaw is List) {
        for (final c in conditionsRaw) {
          if (c is! Map) continue;
          final name = '${c['conditionName'] ?? ''}'.trim();
          if (name.isEmpty) continue;
          verdicts.add(FoodConditionVerdict(
            conditionName: name,
            level: normalizeFoodLevel(c['level']),
            reasoning: '${c['reasoning'] ?? ''}',
          ));
        }
      }
      final foodKey = key.toString().trim().toLowerCase();
      if (foodKey.isNotEmpty && levels.isNotEmpty) {
        out[foodKey] = FoodCheckResult(
            foodName: foodKey,
            levels: levels,
            conditionVerdicts: verdicts);
      }
    });
    return out;
  } catch (_) {
    return {};
  }
}

/// Storage seam for the food encyclopedia (injectable for tests).
abstract class FoodHistoryStore {
  Future<String?> loadEncyclopediaJson();
  Future<void> saveEncyclopediaJson(String json);

  /// Account-ownership enforcement (founder seed findings,
  /// Oct 28, 2026): drop any stored history that does not belong
  /// to [email] and stamp the store to [email]. Default no-op so
  /// test fakes keep compiling; [SecureFoodHistoryStore] overrides
  /// with the real owner check.
  Future<bool> clearIfOwnerMismatch(String? email) async => false;
}

/// Secure-storage-backed [FoodHistoryStore] (Android Keystore
/// EncryptedSharedPreferences, the app's standard local store).
class SecureFoodHistoryStore implements FoodHistoryStore {
  static const String storageKey = 'food_checker_history';
  static const String ownerKey = 'food_checker_history_owner';
  final FlutterSecureStorage _storage;

  const SecureFoodHistoryStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<String?> loadEncyclopediaJson() => _storage.read(key: storageKey);

  @override
  Future<void> saveEncyclopediaJson(String json) =>
      _storage.write(key: storageKey, value: json);

  /// Founder seed findings (Oct 28, 2026): the persisted food
  /// history is one account's content, but the key was global and
  /// NO path ever cleared it — a new account opening the Food
  /// Checker inherited the previous account's checked foods. When
  /// the stamped owner differs from [email] (including legacy
  /// unstamped history), the history is wiped and re-stamped.
  /// Returns true when a wipe happened. Never throws.
  @override
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final e = email?.trim().toLowerCase();
    if (e == null || e.isEmpty) return false;
    try {
      final owner =
          (await _storage.read(key: ownerKey))?.trim().toLowerCase();
      if (owner == e) return false;
      final had = (owner != null && owner.isNotEmpty) ||
          (await _storage.read(key: storageKey)) != null;
      if (had) await _storage.delete(key: storageKey);
      await _storage.write(key: ownerKey, value: e);
      return had;
    } catch (_) {
      return false;
    }
  }
}

/// The request body the native screen sends to `POST api/ai/advice`:
/// a dummy "Food Sensitivity Scan" log entry plus the prompt as userContext.
Map<String, dynamic> buildFoodAiRequestBody(List<String> items,
    {List<String> conditions = const []}) {
  return {
    'entries': [
      {
        'id': 99999,
        'categoryId': 7,
        'body': 'Food Sensitivity Scan',
        'chips': '',
        'manualText': 'Food Sensitivity Scan',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'updatedAt': 0,
      },
    ],
    'categories': <String, dynamic>{},
    'userContext': buildFoodPrompt(items, conditions: conditions),
  };
}

/// Round 18, Team D — Food Sensitivity tool screen.
///
/// AI sensitivity checker ported from `FoodScreen.kt` + `FoodViewModel.kt`:
/// type food(s) → the VM's prompt is sent to `POST api/ai/advice` →
/// parsed results render as expandable cards. Already-checked foods
/// answer instantly from the encyclopedia cache — persisted across
/// sessions since round 48, like native's preferences store. AI
/// failures surface as a visible error banner — results are never
/// invented. Recent searches are the encyclopedia keys sorted
/// alphabetically, native's exact rule (not recency order).
class FoodToolScreen extends StatefulWidget {
  final VoidCallback? onBack;
  final TabsBackend? backend;

  /// Injectable for tests; defaults to secure storage.
  final FoodHistoryStore? historyStore;

  const FoodToolScreen(
      {super.key, this.onBack, this.backend, this.historyStore});

  @override
  State<FoodToolScreen> createState() => _FoodToolScreenState();
}

class _FoodToolScreenState extends State<FoodToolScreen> {
  TabsBackend get _backend => widget.backend ?? TabsBackend();
  FoodHistoryStore get _historyStore =>
      widget.historyStore ?? const SecureFoodHistoryStore();

  final TextEditingController _input = TextEditingController();

  bool _loading = false;
  String? _error;
  List<FoodCheckResult> _results = const [];
  final Map<String, FoodCheckResult> _encyclopedia = {};
  List<String> _conditions = const [];
  final Map<String, bool> _expanded = {};
  bool _checkInFlight = false;

  /// Vera 5c gate (VC 100110 fix round): persists are suppressed
  /// until the encyclopedia load has SETTLED (its guarded attempt
  /// completed or failed). The owner-enforcement read that precedes
  /// the load has no timeout — if it wedges, the load never runs
  /// and the in-memory map stays history-less; a whole-value
  /// persist from that map would silently destroy every persisted
  /// checked-food entry. While this flag is false, checks still
  /// work in memory and the stored JSON stays byte-untouched.
  bool _encyclopediaLoadSettled = false;

  /// Set when a persist was suppressed by the gate above; the
  /// deferred persist flushes once the gate opens, so a check
  /// that completed during a merely slow load is still persisted
  /// (from the by-then merged map) instead of being lost.
  bool _persistDeferredWhileGated = false;

  @override
  void initState() {
    super.initState();
    unawaited(_enforceOwnerThenLoad());
    unawaited(_loadConditions());
  }

  /// Founder seed findings (Oct 28, 2026): enforce food-history
  /// ownership against the stored session BEFORE the first load
  /// (the Heart screen's mount-warm pattern), so a previous
  /// account's checked foods can never render for this account.
  /// Enforcement failure falls through to the normal load.
  Future<void> _enforceOwnerThenLoad() async {
    try {
      final email = await SessionStore().readEmail();
      await _historyStore.clearIfOwnerMismatch(email);
    } catch (_) {}
    _loadEncyclopedia();
  }

  /// The user's saved profile conditions, in the order they saved
  /// them. Empty until the read lands, and empty for good if it
  /// fails — the checker then answers in plain marker terms rather
  /// than claiming to know what matters for someone.
  Future<void> _loadConditions() async {
    try {
      final read = await ToolProfileRead.start(_backend);
      final cached = read.cached;
      var fields = cached;
      if (fields == null || !fields.containsKey('conditions')) {
        final pull = await _backend.fetchSyncPull().timeout(
              const Duration(seconds: 6),
            );
        final profile = pull?['profile'];
        if (profile is Map<String, dynamic>) fields = profile;
      }
      final names = collectConditions(
        TabsBackend.decodeProfileList(fields?['conditions']),
      ).map((BodyCondition c) => c.name).toList();
      if (!mounted || names.isEmpty) return;
      setState(() => _conditions = names);
    } catch (_) {
      // No conditions: the plain five-marker reading still works.
    }
  }

  /// Restores the persisted encyclopedia. Guarded with a timeout: a
  /// wedged storage channel must never block the screen — the checker
  /// still works with an empty cache.
  Future<void> _loadEncyclopedia() async {
    try {
      final json = await _historyStore
          .loadEncyclopediaJson()
          .timeout(const Duration(seconds: 3));
      final restored = decodeFoodEncyclopedia(json);
      if (!mounted || restored.isEmpty) return;
      setState(() => _encyclopedia.addAll(restored));
    } catch (_) {
      // Cache stays empty — honest, the checker still works.
    } finally {
      // The load attempt has settled (value or failure): the
      // in-memory map now reflects everything that could be
      // restored, so whole-value persists are safe again. If the
      // enforcement read wedged before this method was ever
      // called, this never runs and the gate stays closed.
      _encyclopediaLoadSettled = true;
      if (mounted &&
          _persistDeferredWhileGated &&
          _encyclopedia.isNotEmpty) {
        _persistDeferredWhileGated = false;
        unawaited(_persistEncyclopedia());
      }
    }
  }

  Future<void> _persistEncyclopedia() async {
    // Vera 5c gate: never whole-value overwrite the persisted
    // history from a map whose load has not settled — it may be
    // missing every previously persisted entry. In-memory results
    // still serve this session; the stored JSON is untouched.
    if (!_encyclopediaLoadSettled) {
      _persistDeferredWhileGated = true;
      return;
    }
    try {
      await _historyStore
          .saveEncyclopediaJson(encodeFoodEncyclopedia(_encyclopedia));
    } catch (_) {
      // Persistence is best-effort; the in-memory cache still serves
      // this session (native logs and continues the same way).
    }
  }

  @override
  void dispose() {
    // Vera 5c residual: a check deferred while gated is
    // session-only once the screen is gone. Clear the deferral
    // without writing, so the load's finally-flush (which runs
    // even after the !mounted return skips the merge) can never
    // whole-value write the unmerged map over persisted history.
    _persistDeferredWhileGated = false;
    _input.dispose();
    super.dispose();
  }

  /// Verbatim-style calm copy from the native AI-failure banner
  /// (`FriendlyErrors` load template, dash-free by design).
  static const String aiErrorCopy =
      'Could not load your data. We could not pull your latest entries. '
      'Anything already saved is still here. Check your connection and try again.';

  Future<void> checkFoodLevels(String rawInput) async {
    if (_checkInFlight) return;
    final items = splitFoodItems(rawInput);
    if (items.isEmpty) return;
    setState(() {
      _checkInFlight = true;
      _loading = true;
      _error = null;
    });
    try {
      final foundInCache = <FoodCheckResult>[];
      final missing = <String>[];
      for (final item in items) {
        final cached = _encyclopedia[item];
        // A cached food only answers for free when it already covers
        // every condition saved now. Add a condition and the foods
        // you checked before it are asked again, rather than
        // answering for a body the check never knew about.
        final covered = cached != null &&
            _conditions.every((c) =>
                cached.coveredConditions.contains(c.toLowerCase()));
        if (cached != null && covered) {
          foundInCache.add(cached);
        } else {
          missing.add(item);
        }
      }
      if (missing.isNotEmpty) {
        const maxAttempts = 3;
        List<FoodCheckResult>? newResults;
        for (var attempt = 1; attempt <= maxAttempts; attempt++) {
          try {
            final response = await _backend.postAi(
                '/api/ai/advice',
                buildFoodAiRequestBody(missing, conditions: _conditions));
            final resultText = response?['result']?.toString();
            if (resultText == null || resultText.trim().isEmpty) {
              throw const FormatException('Empty AI response');
            }
            newResults = parseFoodAiResponse(resultText);
            break;
          } catch (_) {
            if (attempt < maxAttempts) {
              await Future.delayed(Duration(milliseconds: 400 * attempt));
            }
          }
        }
        if (newResults == null) {
          // AI failed after retries: visible error, no fake results.
          if (!mounted) return;
          setState(() => _error = aiErrorCopy);
          return;
        }
        for (final r in newResults) {
          _encyclopedia[r.foodName] = r;
        }
        await _persistEncyclopedia();
      }
      // Assemble results in the user's query order.
      final finalResults = <FoodCheckResult>[];
      for (final item in items) {
        final r = _encyclopedia[item];
        if (r != null) finalResults.add(r);
      }
      if (!mounted) return;
      setState(() {
        _results = finalResults;
        // Verdict-first: the top result opens, the rest stay closed
        // so several foods are comparable at a glance.
        for (var i = 0; i < finalResults.length; i++) {
          _expanded[finalResults[i].foodName] = i == 0;
        }
      });
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _checkInFlight = false;
        });
      }
    }
  }

  /// Native `recentSearches`: encyclopedia keys, sorted, first 20.
  List<String> get _recentSearches =>
      (_encyclopedia.keys.toList()..sort()).take(20).toList();

  String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';


  /// The three step-levels a marker meter can fill to. Unrecognized
  /// AI levels (`normalizeFoodLevel` passes those through verbatim)
  /// fill nothing and stay neutral — never silently shown as Low.
  int _stepsFor(String level) => switch (level) {
        'High' => 3,
        'Medium' => 2,
        'Low' => 1,
        _ => 0,
      };

  Color _levelColor(String level) => switch (level) {
        'High' => NotelColors.error,
        'Medium' => NotelColors.warning,
        'Low' => NotelColors.success,
        _ => NotelColors.textSecondary,
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back,
              color: NotelColors.textPrimary, semanticLabel: 'Back'),
          onPressed: widget.onBack ?? () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Food Sensitivity',
          style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
        children: [
          _searchPill(),
          const SizedBox(height: 8),
          Text(
            'Separate items with a comma or a new line.',
            style: TextStyle(
                fontSize: 11,
                height: 1.4,
                color: NotelColors.textSecondary),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            _errorBanner(_error!),
          ],
          if (_results.isNotEmpty && !_loading) ...[
            const SizedBox(height: 18),
            Text('Results',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary)),
            const SizedBox(height: 12),
            ..._results.map(_resultCard),
          ],
          if (_recentSearches.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Recently Checked',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children:
                  _recentSearches.map((name) => _recentChip(name)).toList(),
            ),
          ],
        ],
      ),
    );
  }

  /// The search field and its Check button in one purple-edged pill.
  Widget _searchPill() {
    final canCheck = _input.text.trim().isNotEmpty && !_loading;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
      decoration: BoxDecoration(
        color: NotelColors.surfaceHigh.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(18),
        border:
            Border.all(color: NotelColors.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.search, size: 18, color: NotelColors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _input,
              minLines: 1,
              maxLines: 3,
              style:
                  TextStyle(fontSize: 14, color: NotelColors.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: 'e.g. spinach, coffee, aged cheese',
                hintStyle: TextStyle(
                    fontSize: 14, color: NotelColors.textSecondary),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (v) => canCheck ? checkFoodLevels(v) : null,
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (_input.text.isNotEmpty && !_loading)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close,
                  size: 18, color: NotelColors.textSecondary),
              onPressed: () => setState(_input.clear),
            ),
          const SizedBox(width: 2),
          FilledButton(
            onPressed: canCheck ? () => checkFoodLevels(_input.text) : null,
            style: FilledButton.styleFrom(
              backgroundColor: NotelColors.primary,
              disabledBackgroundColor:
                  NotelColors.surfaceHigh.withValues(alpha: 0.15),
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              minimumSize: const Size(0, 40),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: _loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2),
                  )
                : const Text('Check',
                    style: TextStyle(
                        fontSize: 13,
                        color: Colors.white,
                        fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: NotelColors.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NotelColors.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 20, color: NotelColors.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13, color: NotelColors.textPrimary)),
          ),
          IconButton(
            icon: Icon(Icons.close,
                size: 18, color: NotelColors.textSecondary),
            onPressed: () => setState(() => _error = null),
          ),
        ],
      ),
    );
  }

  /// Verdict-first result card: the one-word answer and the count sit
  /// in a tinted header, the five marker meters and their reasoning
  /// open on tap.
  Widget _resultCard(FoodCheckResult result) {
    final expanded = _expanded[result.foodName] ?? false;
    final verdict = foodVerdict(result, conditions: _conditions);
    final tint = _levelColor(verdict.level);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tint.withValues(alpha: 0.25)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () =>
            setState(() => _expanded[result.foodName] = !expanded),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.11),
                border: Border(
                  bottom: BorderSide(
                      color: tint.withValues(alpha: expanded ? 0.22 : 0)),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.restaurant, size: 20, color: tint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_capitalize(result.foodName),
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: NotelColors.textPrimary)),
                        const SizedBox(height: 2),
                        Text(verdict.summary,
                            style: TextStyle(
                                fontSize: 12,
                                color: NotelColors.textSecondary)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(verdict.label,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: tint)),
                      const SizedBox(height: 2),
                      Text(expanded ? 'Tap to close' : 'Tap for why',
                          style: TextStyle(
                              fontSize: 11,
                              color: NotelColors.textSecondary)),
                    ],
                  ),
                ],
              ),
            ),
            if (expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ..._forYouRows(result),
                    ...result.levels.map(_topicRow),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The per-condition block that opens the card body: one row per
  /// condition the user has saved, with what this food does to it.
  /// Nothing is drawn when no conditions are saved, or when the check
  /// that produced this food knew of none.
  List<Widget> _forYouRows(FoodCheckResult result) {
    if (_conditions.isEmpty) return const [];
    final wanted = {for (final c in _conditions) c.toLowerCase()};
    final rows = [
      for (final v in result.conditionVerdicts)
        if (wanted.contains(v.conditionName.toLowerCase())) v,
    ];
    if (rows.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text('FOR YOU',
            style: TextStyle(
                fontSize: 10,
                letterSpacing: 0.8,
                fontWeight: FontWeight.bold,
                color: NotelColors.textSecondary)),
      ),
      for (final v in rows)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _levelColor(v.level).withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: _levelColor(v.level).withValues(alpha: 0.3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(v.conditionName,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: NotelColors.textPrimary)),
                  ),
                  Text(v.level,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: _levelColor(v.level))),
                ],
              ),
              const SizedBox(height: 4),
              Text(v.reasoning,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: NotelColors.textSecondary)),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 10),
        child: Text('ALL MARKERS',
            style: TextStyle(
                fontSize: 10,
                letterSpacing: 0.8,
                fontWeight: FontWeight.bold,
                color: NotelColors.textSecondary)),
      ),
    ];
  }

  /// One marker: name, a three-step meter filled to its level, and the
  /// AI's one-sentence reason underneath.
  Widget _topicRow(FoodTopicLevel topic) {
    final color = _levelColor(topic.level);
    final steps = _stepsFor(topic.level);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(topic.topicName,
                          style: TextStyle(
                              fontSize: 13,
                              color: NotelColors.textPrimary)),
                    ),
                    // Marks the markers the user's own conditions
                    // care about, so the list has an order to read
                    // it in.
                    if (markersForConditions(_conditions)
                        .contains(topic.topicName)) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: NotelColors.primary
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text('yours',
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                color: NotelColors.primary)),
                      ),
                    ],
                  ],
                ),
              ),
              if (steps == 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: color.withValues(alpha: 0.4)),
                  ),
                  child: Text(topic.level,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: color)),
                )
              else
                Semantics(
                  label: '${topic.topicName} ${topic.level}',
                  child: Row(
                    children: [
                      for (var i = 1; i <= 3; i++) ...[
                        if (i > 1) const SizedBox(width: 6),
                        Container(
                          width: 26,
                          height: 7,
                          decoration: BoxDecoration(
                            // Unfilled steps keep a faint tint of the
                            // marker's own colour: on the near-black
                            // surface a grey track all but vanishes,
                            // and then a Low meter reads as a bar
                            // rather than as one step of three.
                            color: i <= steps
                                ? color
                                : color.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(topic.reasoning,
              style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: NotelColors.textSecondary)),
        ],
      ),
    );
  }

  Widget _recentChip(String name) {
    final result = _encyclopedia[name];
    final color = result == null
        ? NotelColors.textSecondary
        : _levelColor(
            foodVerdict(result, conditions: _conditions).level);
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: _loading
          ? null
          : () {
              _input.text = name;
              checkFoodLevels(name);
            },
      child: SizedBox(
        height: 48,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: NotelColors.surfaceHigh.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 7),
                  Text(_capitalize(name),
                      style: TextStyle(
                          fontSize: 12,
                          color: NotelColors.textSecondary)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
