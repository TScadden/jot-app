import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/crash_reporting.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Chests (founder-approved, Nov 26, 2026 — mock v5 "Build it").
///
/// A chest drops server-side when a genuinely completed day
/// increments the streak (20% roll, 7-day dry-spell guarantee;
/// grace/freeze days never roll). The client NEVER rolls and never
/// mints: it syncs the unopened inventory from `GET /api/chests`,
/// and opening is ONE idempotent `POST /api/chests/:id/open` call
/// made on ENTRY to the open flow — the server rolls the 3 tap
/// outcomes, grants the gems in the same transaction, and returns
/// the script ([ChestOpenResult]) the animation presents. Leaving
/// the flow early can never lose gems: they are already granted.
///
/// Copy: every user-facing chests string lives in [ChestCopy],
/// byte-exact from Juno's FINAL ruling (build-chests/JUNO-RULING.md,
/// Nov 26, 2026) — numbering below is the ruling's. Vera diffs the
/// build against that file.
abstract final class ChestCopy {
  // ── Inbox sheet ─────────────────────────────────────────────
  /// Ruling #1.
  static const String sheetTitle = 'Chests';

  /// Ruling #2.
  static const String emptyState =
      'No chests yet. Finish your day for a chance at a chest.';

  /// Ruling #6.
  static const String openAction = 'Open';

  /// Ruling #7 — shown when the inventory load fails, so a failed
  /// load never reads as an empty inventory.
  static const String loadError = "Couldn't load your chests.";

  /// Ruling #8.
  static const String loadRetry = 'Try again';

  // ── Open-flow error (ruling #21–#23) ────────────────────────
  static const String openError = "Couldn't open that chest.";
  static const String openRetry = 'Try again';
  static const String openLater = 'Later';

  // ── Open flow (founder-approved on screen in mock v5) ───────
  // Reel redesign (Dec 19, 2026): spins, not chances; the reward
  // number and its "gems" label are set on separate lines.
  static const String tapTap = 'Tap to spin';
  static const String oneChanceLeft = '1 spin left';
  static const String tapToOpen = 'Tap to open';
  static String plusGems(int n) => '+$n';
  static const String gemsLabel = 'gems';
  static String worth(int gems) => 'Worth $gems gems';
  static const String rewardCaption =
      'You earned a reward for finishing your day!';
  static const String continueLabel = 'CONTINUE';
}

/// The nine chests the founder approved on Dec 22, 2026. The server
/// sends the lowercase name as a chest's `tier`; the two legacy
/// names from the Nov 26 model (`streak`, `mega`) map onto the
/// closest new art rather than needing sprites of their own.
enum ChestKind {
  daily,
  water,
  sleep,
  heart,
  movement,
  labs,
  milestone,
  comeback,
  mystery;

  static ChestKind fromWire(Object? raw) {
    if (raw is! String) return ChestKind.daily;
    switch (raw.toLowerCase()) {
      case 'water':
        return ChestKind.water;
      case 'sleep':
        return ChestKind.sleep;
      case 'heart':
        return ChestKind.heart;
      case 'movement':
        return ChestKind.movement;
      case 'labs':
        return ChestKind.labs;
      case 'milestone':
      case 'mega': // legacy tier, Nov 26 model
        return ChestKind.milestone;
      case 'comeback':
        return ChestKind.comeback;
      case 'mystery':
        return ChestKind.mystery;
      case 'streak': // legacy tier, Nov 26 model
      case 'daily':
      default:
        return ChestKind.daily;
    }
  }

  /// The chest's name on screen.
  String get label => switch (this) {
    ChestKind.daily => 'Daily',
    ChestKind.water => 'Water',
    ChestKind.sleep => 'Sleep',
    ChestKind.heart => 'Heart',
    ChestKind.movement => 'Movement',
    ChestKind.labs => 'Labs',
    ChestKind.milestone => 'Milestone',
    ChestKind.comeback => 'Comeback',
    ChestKind.mystery => 'Mystery',
  };

  /// Inbox row name.
  String get rowName => '$label Chest';

  /// The old three-tier bucket this chest reads as, for the code
  /// paths that still speak tiers.
  ChestTier get legacyTier => switch (this) {
    ChestKind.daily => ChestTier.daily,
    ChestKind.milestone => ChestTier.mega,
    _ => ChestTier.streak,
  };
}

/// What a chest rolled. The rarity decides the chest you got and
/// what it pays (founder, Dec 22, 2026): common 60% / uncommon 22% /
/// rare 11% / epic 5% / mythic 1.5% / legendary 0.5%. The odds
/// themselves live on the server — the client only ever renders the
/// roll it was handed.
enum ChestRarity {
  common,
  uncommon,
  rare,
  epic,
  mythic,
  legendary;

  static ChestRarity? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final r in ChestRarity.values) {
      if (r.name == raw.toLowerCase()) return r;
    }
    return null;
  }

  /// Reel label, in caps.
  String get stageLabel => switch (this) {
    ChestRarity.common => 'COMMON',
    ChestRarity.uncommon => 'UNCOMMON',
    ChestRarity.rare => 'RARE',
    ChestRarity.epic => 'EPIC',
    ChestRarity.mythic => 'MYTHIC',
    ChestRarity.legendary => 'LEGENDARY',
  };

  /// Gems a chest of this rarity pays. Mythic and legendary pay no
  /// gems at all — their reward is the token and the free level.
  int get payout => switch (this) {
    ChestRarity.common => 10,
    ChestRarity.uncommon => 25,
    ChestRarity.rare => 50,
    ChestRarity.epic => 150,
    ChestRarity.mythic => 0,
    ChestRarity.legendary => 0,
  };
}

/// The reward a chest pays beyond gems.
enum ChestReward {
  doubleGems,
  freeLevel,
  freeze;

  static ChestReward? tryParse(Object? raw) {
    if (raw is! String) return null;
    switch (raw) {
      case 'double_gems':
        return ChestReward.doubleGems;
      case 'free_level':
        return ChestReward.freeLevel;
      case 'freeze':
        return ChestReward.freeze;
    }
    return null;
  }

  /// The line the open screen shows under the gems.
  String get label => switch (this) {
    ChestReward.doubleGems => 'Double gems on your next chest',
    ChestReward.freeLevel => 'A free level',
    ChestReward.freeze => 'A streak freeze',
  };
}

/// The three chest tiers. Server strings are the lowercase names;
/// payouts are the locked mechanics (founder, Nov 25, 2026):
/// Daily 10 / Streak 25 / MEGA 100 gems by FINAL tier.
enum ChestTier {
  daily,
  streak,
  mega;

  static ChestTier? tryParse(Object? raw) {
    if (raw is! String) return null;
    switch (raw.toLowerCase()) {
      case 'daily':
        return ChestTier.daily;
      case 'streak':
        return ChestTier.streak;
      case 'mega':
        return ChestTier.mega;
    }
    return null;
  }

  /// The wire name the server uses.
  String get wireName => name;

  /// The bare tier name: Daily / Streak / MEGA, no "Chest"
  /// suffix (the dev sim's tier chips use it).
  String get dropName => switch (this) {
    ChestTier.daily => 'Daily',
    ChestTier.streak => 'Streak',
    ChestTier.mega => 'MEGA',
  };

  /// Inbox row name (ruling #3–#5).
  String get rowName => switch (this) {
    ChestTier.daily => 'Daily Chest',
    ChestTier.streak => 'Streak Chest',
    ChestTier.mega => 'MEGA Chest',
  };

  /// Open-flow stage label (caps, tier-colored).
  String get stageLabel => switch (this) {
    ChestTier.daily => 'DAILY',
    ChestTier.streak => 'STREAK',
    ChestTier.mega => 'MEGA',
  };

  /// Gems paid when a chest FINISHES at this tier.
  int get payout => switch (this) {
    ChestTier.daily => 10,
    ChestTier.streak => 25,
    ChestTier.mega => 100,
  };

  /// The next tier up on a successful upgrade tap; MEGA is
  /// terminal (null).
  ChestTier? get upgraded => switch (this) {
    ChestTier.daily => ChestTier.streak,
    ChestTier.streak => ChestTier.mega,
    ChestTier.mega => null,
  };

  String get spriteAsset => 'assets/chests/chest_$wireName.png';
  String get goldSpriteAsset => 'assets/chests/chest_${wireName}_gold.png';
}

/// One unopened chest from `GET /api/chests`.
class ChestItem {
  final String id;
  final ChestTier tier;

  /// Which of the nine chests this is. Parsed from the same `tier`
  /// string: the server widened it from three tiers to nine chest
  /// types on Dec 22, 2026, and legacy rows fall back to the
  /// closest art.
  final ChestKind kind;
  final DateTime? createdAt;

  const ChestItem({
    required this.id,
    required this.tier,
    this.kind = ChestKind.daily,
    this.createdAt,
  });

  static ChestItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final rawTier = raw['tier'];
    if (id is! String || id.isEmpty || rawTier is! String) return null;
    final createdRaw = raw['createdAt'];
    return ChestItem(
      id: id,
      // A nine-type name has no legacy tier of its own: map it onto
      // the closest one, which only the dev sim and the old sprite
      // paths still read.
      tier: ChestTier.tryParse(rawTier) ??
          ChestKind.fromWire(rawTier).legacyTier,
      kind: ChestKind.fromWire(rawTier),
      createdAt: createdRaw is String ? DateTime.tryParse(createdRaw) : null,
    );
  }
}

/// The scripted outcome of `POST /api/chests/:id/open`: the 3 tap
/// outcomes (true = that tap upgrades), the final tier, and the
/// gems the server already granted in the same transaction.
class ChestOpenResult {
  final List<bool> tapOutcomes;
  final ChestTier finalTier;

  /// The chest the roll landed on, and the rarity behind it. Both
  /// were decided when the chest dropped; the taps only reveal them.
  final ChestKind finalKind;
  final ChestRarity? rarity;

  /// The rarity the reel shows after each tap, straight from the
  /// server, so the client never has to work the climb out itself.
  final List<ChestRarity> revealSteps;

  /// What the chest paid beyond gems, if anything.
  final ChestReward? reward;
  final int gemsGranted;
  final int newBalance;

  const ChestOpenResult({
    required this.tapOutcomes,
    required this.finalTier,
    this.finalKind = ChestKind.daily,
    this.rarity,
    this.revealSteps = const [],
    this.reward,
    required this.gemsGranted,
    required this.newBalance,
  });

  static ChestOpenResult? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final outcomesRaw = raw['tapOutcomes'];
    if (outcomesRaw is! List || outcomesRaw.length != 3) return null;
    final outcomes = <bool>[];
    for (final o in outcomesRaw) {
      if (o is! bool) return null;
      outcomes.add(o);
    }
    final rawFinal = raw['finalTier'];
    final gems = raw['gemsGranted'];
    final balance = raw['newBalance'];
    if (rawFinal is! String || gems is! int || balance is! int) return null;
    final stepsRaw = raw['revealSteps'];
    final steps = <ChestRarity>[];
    if (stepsRaw is List) {
      for (final s in stepsRaw) {
        final r = ChestRarity.tryParse(s);
        if (r != null) steps.add(r);
      }
    }
    return ChestOpenResult(
      tapOutcomes: outcomes,
      finalTier: ChestTier.tryParse(rawFinal) ?? ChestTier.daily,
      finalKind: ChestKind.fromWire(rawFinal),
      rarity: ChestRarity.tryParse(raw['rarity']),
      revealSteps: steps,
      reward: ChestReward.tryParse(raw['reward']),
      gemsGranted: gems,
      newBalance: balance,
    );
  }

  /// The rarity the reel shows after [tapsUsed] taps. Falls back to
  /// the start rarity when the server sent no steps (a chest dropped
  /// under the Nov 26 model).
  ChestRarity rarityAfter(int tapsUsed) {
    if (revealSteps.isEmpty) return rarity ?? ChestRarity.common;
    final i = (tapsUsed - 1).clamp(0, revealSteps.length - 1);
    return tapsUsed <= 0 ? ChestRarity.common : revealSteps[i];
  }

  /// The tier the chest shows after [tapsUsed] chance taps from
  /// [start]: each scripted true upgrades one tier (MEGA stays).
  static ChestTier tierAfter(
    ChestTier start,
    List<bool> outcomes,
    int tapsUsed,
  ) {
    var tier = start;
    final n = tapsUsed.clamp(0, outcomes.length);
    for (var i = 0; i < n; i++) {
      if (outcomes[i]) tier = tier.upgraded ?? tier;
    }
    return tier;
  }
}

/// A fresh drop, as carried by the settlement payload's
/// `chestDropped: { id, tier } | null` contract (CHESTS UX/protocol
/// decision, Nov 26, 2026).
class ChestDrop {
  final String id;
  final ChestTier tier;

  /// Which of the nine chests dropped (CHEST SET package,
  /// Dec 22, 2026). The server sends the chest's own name in the
  /// payload's `tier` field; legacy rows map onto Daily/Milestone.
  final ChestKind kind;

  const ChestDrop({
    required this.id,
    required this.tier,
    this.kind = ChestKind.daily,
  });

  /// Parse the `chestDropped` field out of a settlement /
  /// daily-summary payload. Null when the field is absent, null,
  /// or malformed — a malformed drop must never prompt.
  static ChestDrop? parseChestDropped(Map<String, dynamic>? payload) {
    if (payload == null) return null;
    final raw = payload['chestDropped'];
    if (raw is! Map) return null;
    final id = raw['id'];
    final wire = raw['tier'];
    if (id is! String || id.isEmpty || wire is! String || wire.isEmpty) {
      return null;
    }
    // A chest name we don't know is still a chest: fall back to the
    // Daily art rather than dropping the prompt. Only a missing or
    // non-string name is malformed.
    final kind = ChestKind.fromWire(wire);
    final tier = ChestTier.tryParse(wire) ?? kind.legacyTier;
    return ChestDrop(id: id, tier: tier, kind: kind);
  }
}

/// Network seams (the GemService idiom): production binds the
/// [TabsBackend] methods; tests inject fakes.
typedef ChestInventoryFetch = Future<List<ChestItem>?> Function();
typedef ChestOpenCall = Future<ChestOpenResult?> Function(String chestId);

/// Client state for chests: the unopened inventory (the Home gem
/// pill badge + the inbox sheet read it), plus the persisted set
/// of chest ids this device has already SEEN — a chest is
/// reported as a fresh drop only when it appears after a
/// settlement and was never seen before, never for a backlog
/// discovered at first sync.
class ChestService extends ChangeNotifier {
  ChestService({
    ChestInventoryFetch? fetchInventory,
    ChestOpenCall? openCall,
    TabsBackend? backend,
    Future<String?> Function(String key)? readValue,
    Future<void> Function(String key, String value)? writeValue,
  }) : _fetchInventory =
           fetchInventory ?? _backendFetch(backend ?? TabsBackend()),
       _openCall = openCall ?? _backendOpen(backend ?? TabsBackend()),
       _readValue =
           readValue ?? ((key) => const FlutterSecureStorage().read(key: key)),
       _writeValue =
           writeValue ??
           ((key, value) =>
               const FlutterSecureStorage().write(key: key, value: value));

  ChestService._singleton() : this();

  /// The production inventory seam: `GET /api/chests`, parsed
  /// defensively — a malformed payload fails the sync (null), it
  /// never invents chests.
  static ChestInventoryFetch _backendFetch(TabsBackend backend) =>
      () async => parseInventory(await backend.fetchChestsRaw());

  static ChestOpenCall _backendOpen(TabsBackend backend) =>
      (id) async => ChestOpenResult.fromJson(await backend.openChestRaw(id));

  /// Parse a `GET /api/chests` body: `{ chests: [...] }`. Null
  /// when the body or its list is malformed; individual malformed
  /// rows are skipped, never fabricated.
  static List<ChestItem>? parseInventory(Map<String, dynamic>? body) {
    if (body == null) return null;
    final raw = body['chests'];
    if (raw is! List) return null;
    final items = <ChestItem>[];
    for (final row in raw) {
      final item = ChestItem.fromJson(row);
      if (item != null) items.add(item);
    }
    return items;
  }

  static final ChestService instance = ChestService._singleton();

  static const String _knownIdsKey = 'chests_known_ids_v1';

  final ChestInventoryFetch _fetchInventory;
  final ChestOpenCall _openCall;

  /// Known-ids persistence seams (the GemService idiom): default
  /// to secure storage; tests inject in-memory functions.
  final Future<String?> Function(String key) _readValue;
  final Future<void> Function(String key, String value) _writeValue;

  List<ChestItem> _inventory = const [];
  bool _loaded = false;
  Set<String>? _knownIds;

  /// Unopened chests, in server order (newest first within the
  /// payload's ordering). Empty until the first successful sync.
  List<ChestItem> get inventory => _inventory;
  bool get loaded => _loaded;
  int get totalCount => _inventory.length;

  /// Unopened chests grouped by which of the nine chests they are
  /// (CHEST SET package, Dec 22, 2026). Replaces the tier grouping
  /// for display: a chest is a Water chest or a Labs chest now,
  /// not a tier.
  Map<ChestKind, List<ChestItem>> get groupedByKind {
    final out = <ChestKind, List<ChestItem>>{};
    for (final chest in _inventory) {
      (out[chest.kind] ??= <ChestItem>[]).add(chest);
    }
    return out;
  }

  Map<ChestTier, int> get countsByTier {
    final counts = <ChestTier, int>{};
    for (final chest in _inventory) {
      counts[chest.tier] = (counts[chest.tier] ?? 0) + 1;
    }
    return counts;
  }

  /// Inventory grouped for the inbox sheet: tiers in MEGA →
  /// Streak → Daily display order is NOT used; groups follow the
  /// locked brief (grouped by tier, newest first within a tier —
  /// the payload order is preserved inside each group).
  Map<ChestTier, List<ChestItem>> get groupedByTier {
    final groups = <ChestTier, List<ChestItem>>{};
    for (final chest in _inventory) {
      groups.putIfAbsent(chest.tier, () => []).add(chest);
    }
    return groups;
  }

  Future<Set<String>> _loadKnownIds() async {
    if (_knownIds != null) return _knownIds!;
    var ids = <String>{};
    try {
      final raw = await _readValue(_knownIdsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          ids = decoded.whereType<String>().toSet();
        }
      }
    } catch (_) {
      ids = <String>{};
    }
    return _knownIds = ids;
  }

  Future<void> _persistKnownIds() async {
    final ids = _knownIds;
    if (ids == null) return;
    try {
      await _writeValue(_knownIdsKey, jsonEncode(ids.toList()));
    } catch (_) {
      // Persistence failure only weakens fresh-drop dedupe; the
      // inventory itself is unaffected.
    }
  }

  /// Sync the inventory from the server. Returns the fetched list,
  /// or null on failure (the previous inventory stands). Every id
  /// seen is recorded as known EXCEPT when [detectDrop] is armed by
  /// a settlement — see [syncAfterSettlement].
  Future<List<ChestItem>?> syncInventory() async {
    final fetched = await _fetchInventory();
    if (fetched == null) return null;
    _inventory = fetched;
    _loaded = true;
    final known = await _loadKnownIds();
    known.addAll(fetched.map((c) => c.id));
    await _persistKnownIds();
    notifyListeners();
    return fetched;
  }

  /// Settlement-time sync: returns ALL the fresh [ChestDrop]s —
  /// every chest in the fetched inventory this device has never
  /// seen, in payload order (the server creates the rows at
  /// settlement, so a post-settlement sync is where the
  /// contract's `chestDropped` becomes visible client-side). The
  /// list is empty when nothing new dropped or the fetch failed.
  /// New ids are recorded as known either way, so each drop is
  /// reported exactly once.
  Future<List<ChestDrop>> syncAfterSettlement() async {
    final knownBefore = Set<String>.of(await _loadKnownIds());
    final fetched = await _fetchInventory();
    if (fetched == null) return const [];
    _inventory = fetched;
    _loaded = true;
    final drops = <ChestDrop>[
      for (final chest in fetched)
        if (!knownBefore.contains(chest.id))
          ChestDrop(id: chest.id, tier: chest.tier),
    ];
    final known = await _loadKnownIds();
    known.addAll(fetched.map((c) => c.id));
    await _persistKnownIds();
    notifyListeners();
    return drops;
  }

  /// Open one chest: the single idempotent server call. On success
  /// the chest leaves the local inventory and the result script is
  /// returned; the caller adopts [ChestOpenResult.newBalance]
  /// through the gem balance source. Null on failure — the chest
  /// stays in the inbox and can be retried (a retry replays the
  /// recorded outcome server-side, never a second grant).
  Future<ChestOpenResult?> openChest(String chestId) async {
    ChestOpenResult? result;
    try {
      result = await _openCall(chestId);
    } catch (e, s) {
      CrashReporting.captureError(
        e,
        stackTrace: s,
        staticMessage: 'chest open failed',
      );
      return null;
    }
    if (result == null) return null;
    _inventory = _inventory.where((c) => c.id != chestId).toList();
    notifyListeners();
    return result;
  }

  @visibleForTesting
  void debugReset() {
    _inventory = const [];
    _loaded = false;
    _knownIds = null;
  }
}
