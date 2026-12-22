import 'package:flutter/foundation.dart';

import 'tabs_backend.dart';

/// XP and levels (CHEST SET package, founder, Dec 22, 2026).
///
/// The total is server-authoritative, exactly like gems: this
/// service never computes XP, it reads what the server says and
/// renders it. Awards go through `POST /api/xp/award` with a key;
/// the server derives the amount from the key, bounds it against
/// the evidence it holds, and ignores anything the client claims.
///
/// The anti-farming rule, which the server enforces and this file
/// only has to respect: no key pays per log entry. Finishing a day,
/// a goal, a spike review and a lab result pay once each; logging
/// pays once per 30-minute slot.
@immutable
class XpState {
  const XpState({
    required this.level,
    required this.xpTotal,
    required this.xpIntoLevel,
    required this.xpForNextLevel,
    required this.bonusLevels,
  });

  final int level;
  final int xpTotal;
  final int xpIntoLevel;
  final int xpForNextLevel;

  /// Levels won outright — the free level a legendary chest pays.
  final int bonusLevels;

  static const XpState empty = XpState(
    level: 1,
    xpTotal: 0,
    xpIntoLevel: 0,
    xpForNextLevel: 100,
    bonusLevels: 0,
  );

  /// How far through the current level, 0..1.
  double get progress {
    if (xpForNextLevel <= 0) return 0;
    return (xpIntoLevel / xpForNextLevel).clamp(0.0, 1.0);
  }

  int get xpToNextLevel => (xpForNextLevel - xpIntoLevel).clamp(0, 1 << 30);

  static XpState? fromJson(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final level = raw['level'];
    final total = raw['xpTotal'];
    final into = raw['xpIntoLevel'];
    final needed = raw['xpForNextLevel'];
    if (level is! int || total is! int || into is! int || needed is! int) {
      return null;
    }
    final bonus = raw['bonusLevels'];
    return XpState(
      level: level,
      xpTotal: total,
      xpIntoLevel: into,
      xpForNextLevel: needed,
      bonusLevels: bonus is int ? bonus : 0,
    );
  }
}

/// How XP is earned, as shown on the Profile screen. The amounts
/// mirror the server's table (src/services/levels.js); the server
/// is the one that pays, so a mismatch here is a copy bug, never a
/// payout bug.
@immutable
class XpEarnRule {
  const XpEarnRule(this.label, this.amount);
  final String label;
  final int amount;
}

abstract final class XpCopy {
  static const String screenTitle = 'Profile';
  static const String earnHeading = 'How you earn XP';

  static String levelLabel(int level) => 'LEVEL $level';
  static String barLine(int into, int needed) => '$into / $needed XP';
  static String toNextLine(int remaining, int nextLevel) =>
      '$remaining XP to Level $nextLevel';

  static const List<XpEarnRule> earnRules = [
    XpEarnRule('Finish a day', 20),
    XpEarnRule('Log something (once every 30 min)', 10),
    XpEarnRule('Hit your water goal', 10),
    XpEarnRule("Log a full night's sleep", 10),
    XpEarnRule('Review a heart spike', 25),
    XpEarnRule('Add a lab result', 40),
  ];

  static String xpAmount(int n) => '+$n XP';
}

typedef XpFetch = Future<Map<String, dynamic>?> Function();
typedef XpAward =
    Future<({int? statusCode, Map<String, dynamic>? body})> Function(
      String key,
    );

class XpService extends ChangeNotifier {
  XpService({XpFetch? fetch, XpAward? award, TabsBackend? backend})
    : _fetch = fetch ?? (backend ?? TabsBackend()).fetchXpRaw,
      _award = award ?? (backend ?? TabsBackend()).awardXpRaw;

  XpService._singleton() : this();

  static final XpService instance = XpService._singleton();

  final XpFetch _fetch;
  final XpAward _award;

  XpState _state = XpState.empty;
  bool _loaded = false;

  XpState get state => _state;

  /// False until the first successful read — the Profile screen
  /// shows a resting state rather than a fabricated level 1.
  bool get loaded => _loaded;

  /// Read the server's level state. Returns false and changes
  /// nothing when the call fails or the payload is malformed.
  Future<bool> sync() async {
    final parsed = XpState.fromJson(await _fetch());
    if (parsed == null) return false;
    _state = parsed;
    _loaded = true;
    notifyListeners();
    return true;
  }

  /// Award one key. Returns true when the server awarded it or
  /// replayed it (either way the XP is banked), false when it
  /// refused or the call failed — a 409 `award_not_ready` is the
  /// server saying "not yet", so the caller should keep the key and
  /// try again on a later sync rather than dropping it.
  Future<bool> awardKey(String key) async {
    final res = await _award(key);
    if (res.statusCode != 200) return false;
    final parsed = XpState.fromJson(res.body);
    if (parsed != null) {
      _state = parsed;
      _loaded = true;
      notifyListeners();
    }
    return true;
  }

  /// The key for logging something at [at]: the 30-minute slot it
  /// falls in, in UTC, which is what caps the award at one per half
  /// hour however many entries land inside it.
  static String logSlotKey(DateTime at) {
    final utc = at.toUtc();
    final slotMinute = utc.minute < 30 ? '00' : '30';
    final y = utc.year.toString().padLeft(4, '0');
    final mo = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    final h = utc.hour.toString().padLeft(2, '0');
    return 'log:$y-$mo-${d}T$h:$slotMinute';
  }

  /// Test seam: adopt a state without a round trip.
  @visibleForTesting
  void adoptForTest(XpState state) {
    _state = state;
    _loaded = true;
    notifyListeners();
  }
}
