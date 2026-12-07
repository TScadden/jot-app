/// Water / Liquid Intake (Dec 5, 2026) — data models.
///
/// Contract: build-water-intake ACCEPTANCE.md (D1–D14) + SPEC.md.
///
/// - Integer millilitres are canonical everywhere (D8). Display
///   conversion and rounding happen only in the formatters below.
/// - Every entry stores its Tabs day at write time (D9) and is never
///   re-bucketed by a later boundary or time-zone change.
/// - Totals are never stored: they are summed from entries (D9).
library;

import 'dart:ui' show PlatformDispatcher;

/// Drink types (D6). Every type counts at 100% toward the goal except
/// [ivFluids], which is recorded but excluded from the bottle and the
/// goal by default (IV fluids are not a drink).
enum DrinkType {
  water,
  electrolyte,
  coffeeTea,
  juiceSoda,
  milk,
  other,
  ivFluids,
}

/// Where an entry's amount came from (D1): a number the user stated, a
/// serving word resolved to the user's configured serving, or a
/// no-amount mention counted as one Glass and flagged as assumed.
enum AmountSource { stated, serving, assumed }

/// The surface an entry was created from.
enum RouteSource { waterScreen, summaryRow, logParse }

/// Display unit preference (D8). Storage is always ml.
enum WaterUnit { ml, oz }

/// US fluid ounce in ml (SPEC parser grammar §4).
const double kMlPerFlOz = 29.5735;

/// US gallon in ml (display conversion only, rider Dec 5, 2026).
const double kMlPerGallon = 3785.41;

/// Largest single drink the app accepts, in ml (SPEC §4 clamp).
const int kMaxDrinkMl = 5000;

/// Largest daily goal the app accepts, in ml (server ceiling for
/// goal_ml is 20000; SPEC server validation).
const int kMaxGoalMl = 20000;

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
  for (final v in values) {
    if (v.name == raw) return v;
  }
  return fallback;
}

int? _asIntOrNull(Object? v) =>
    v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);

/// The user's three serving sizes (ACCEPTANCE data model defaults).
class WaterServings {
  final int sipMl;
  final int glassMl;
  final int bottleMl;

  const WaterServings({
    this.sipMl = 60,
    this.glassMl = 250,
    this.bottleMl = 500,
  });

  WaterServings copyWith({int? sipMl, int? glassMl, int? bottleMl}) =>
      WaterServings(
        sipMl: sipMl ?? this.sipMl,
        glassMl: glassMl ?? this.glassMl,
        bottleMl: bottleMl ?? this.bottleMl,
      );

  Map<String, dynamic> toJson() => {
    'sipMl': sipMl,
    'glassMl': glassMl,
    'bottleMl': bottleMl,
  };

  static WaterServings fromJson(Object? raw) {
    if (raw is! Map) return const WaterServings();
    int pick(String key, int fallback) {
      final v = _asIntOrNull(raw[key]);
      return (v != null && v > 0 && v <= kMaxDrinkMl) ? v : fallback;
    }

    return WaterServings(
      sipMl: pick('sipMl', 60),
      glassMl: pick('glassMl', 250),
      bottleMl: pick('bottleMl', 500),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WaterServings &&
      other.sipMl == sipMl &&
      other.glassMl == glassMl &&
      other.bottleMl == bottleMl;

  @override
  int get hashCode => Object.hash(sipMl, glassMl, bottleMl);
}

/// Reminder settings (D5): opt-in, default off, time-based only.
/// The window is stored as minutes after local midnight.
class WaterReminderSettings {
  final bool enabled;
  final int intervalHours;
  final int windowStartMinutes;
  final int windowEndMinutes;

  static const List<int> intervalChoices = [2, 3, 4];

  const WaterReminderSettings({
    this.enabled = false,
    this.intervalHours = 3,
    this.windowStartMinutes = 9 * 60,
    this.windowEndMinutes = 21 * 60,
  });

  WaterReminderSettings copyWith({
    bool? enabled,
    int? intervalHours,
    int? windowStartMinutes,
    int? windowEndMinutes,
  }) => WaterReminderSettings(
    enabled: enabled ?? this.enabled,
    intervalHours: intervalHours ?? this.intervalHours,
    windowStartMinutes: windowStartMinutes ?? this.windowStartMinutes,
    windowEndMinutes: windowEndMinutes ?? this.windowEndMinutes,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'intervalHours': intervalHours,
    'windowStartMinutes': windowStartMinutes,
    'windowEndMinutes': windowEndMinutes,
  };

  static WaterReminderSettings fromJson(Object? raw) {
    if (raw is! Map) return const WaterReminderSettings();
    final interval = _asIntOrNull(raw['intervalHours']);
    int minutes(String key, int fallback) {
      final v = _asIntOrNull(raw[key]);
      return (v != null && v >= 0 && v < 24 * 60) ? v : fallback;
    }

    return WaterReminderSettings(
      enabled: raw['enabled'] == true,
      intervalHours: intervalChoices.contains(interval) ? interval! : 3,
      windowStartMinutes: minutes('windowStartMinutes', 9 * 60),
      windowEndMinutes: minutes('windowEndMinutes', 21 * 60),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WaterReminderSettings &&
      other.enabled == enabled &&
      other.intervalHours == intervalHours &&
      other.windowStartMinutes == windowStartMinutes &&
      other.windowEndMinutes == windowEndMinutes;

  @override
  int get hashCode =>
      Object.hash(enabled, intervalHours, windowStartMinutes, windowEndMinutes);
}

/// The display unit a fresh install starts with (D8): fl oz for the
/// US-style locales, ml / L everywhere else.
WaterUnit defaultUnitForLocale([String? countryCode]) {
  final code =
      countryCode ?? PlatformDispatcher.instance.locale.countryCode ?? '';
  const ozCountries = {'US', 'LR', 'MM'};
  return ozCountries.contains(code.toUpperCase()) ? WaterUnit.oz : WaterUnit.ml;
}

/// Per-user settings. The current goal lives in the goal snapshots
/// (D9), not here — [WaterStore.goalForDay] is the only goal reader.
///
/// Founder amendment (Dec 6, 2026): there is NO tracking toggle.
/// The old `featureOn` setting is gone — a goal in effect is what
/// turns tracking on (see [WaterStore.featureEnabled]). Blobs
/// written by older builds still carry the key; it is ignored on
/// read and no longer written.
class WaterSettings {
  final WaterServings servings;
  final WaterUnit displayUnit;
  final WaterReminderSettings reminder;

  const WaterSettings({
    this.servings = const WaterServings(),
    this.displayUnit = WaterUnit.ml,
    this.reminder = const WaterReminderSettings(),
  });

  WaterSettings copyWith({
    WaterServings? servings,
    WaterUnit? displayUnit,
    WaterReminderSettings? reminder,
  }) => WaterSettings(
    servings: servings ?? this.servings,
    displayUnit: displayUnit ?? this.displayUnit,
    reminder: reminder ?? this.reminder,
  );

  Map<String, dynamic> toJson() => {
    'servings': servings.toJson(),
    'displayUnit': displayUnit.name,
    'reminder': reminder.toJson(),
  };

  static WaterSettings fromJson(Object? raw, {WaterUnit? defaultUnit}) {
    if (raw is! Map) {
      return WaterSettings(displayUnit: defaultUnit ?? WaterUnit.ml);
    }
    return WaterSettings(
      servings: WaterServings.fromJson(raw['servings']),
      displayUnit: _enumByName(
        WaterUnit.values,
        raw['displayUnit'],
        defaultUnit ?? WaterUnit.ml,
      ),
      reminder: WaterReminderSettings.fromJson(raw['reminder']),
    );
  }
}

/// One logged drink.
class WaterEntry {
  final String id;
  final int timestampMs;

  /// The Tabs day (`yyyy-MM-dd`) the entry was written under (D9).
  final String tabsDay;
  final int amountMl;
  final AmountSource amountSource;
  final DrinkType drinkType;
  final RouteSource sourceRoute;

  /// Set when derived from a Quick Log entry (SPEC water_derivation).
  final String? logEntryId;

  /// Fingerprint of the log entry text this drink was derived from;
  /// a changed fingerprint re-derives, an unchanged one never
  /// overwrites a user's edit.
  final String? sourceFingerprint;

  /// The log entry this drink is mirrored INTO (water log mirror,
  /// Dec 5, 2026): set only on entries with no source log entry
  /// ([logEntryId] null — Water screen / summary-row drinks), once
  /// the mirror service has staged their log entry. Derived drinks
  /// never carry it: their source log entry IS their log presence.
  final String? mirrorLogEntryId;

  /// Fingerprint of the mirrored log entry's content as last
  /// staged; a changed fingerprint re-stages the mirror exactly
  /// once, restart-safe.
  final String? mirrorFingerprint;
  final int updatedAt;

  const WaterEntry({
    required this.id,
    required this.timestampMs,
    required this.tabsDay,
    required this.amountMl,
    required this.amountSource,
    required this.drinkType,
    required this.sourceRoute,
    this.logEntryId,
    this.sourceFingerprint,
    this.mirrorLogEntryId,
    this.mirrorFingerprint,
    required this.updatedAt,
  });

  /// Whether this drink counts toward the bottle and the goal (D6).
  bool get countsTowardGoal => drinkType != DrinkType.ivFluids;

  bool get isAssumed => amountSource == AmountSource.assumed;

  WaterEntry copyWith({
    int? amountMl,
    AmountSource? amountSource,
    DrinkType? drinkType,
    int? updatedAt,
  }) => WaterEntry(
    id: id,
    timestampMs: timestampMs,
    tabsDay: tabsDay,
    amountMl: amountMl ?? this.amountMl,
    amountSource: amountSource ?? this.amountSource,
    drinkType: drinkType ?? this.drinkType,
    sourceRoute: sourceRoute,
    logEntryId: logEntryId,
    sourceFingerprint: sourceFingerprint,
    mirrorLogEntryId: mirrorLogEntryId,
    mirrorFingerprint: mirrorFingerprint,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  /// A copy with the mirror link set to exactly the given values
  /// (null clears) — [copyWith] cannot clear nullable fields.
  WaterEntry withMirror(String? logEntryId, String? fingerprint) =>
      WaterEntry(
        id: id,
        timestampMs: timestampMs,
        tabsDay: tabsDay,
        amountMl: amountMl,
        amountSource: amountSource,
        drinkType: drinkType,
        sourceRoute: sourceRoute,
        logEntryId: this.logEntryId,
        sourceFingerprint: sourceFingerprint,
        mirrorLogEntryId: logEntryId,
        mirrorFingerprint: fingerprint,
        updatedAt: updatedAt,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'ts': timestampMs,
    'day': tabsDay,
    'ml': amountMl,
    'src': amountSource.name,
    'type': drinkType.name,
    'route': sourceRoute.name,
    if (logEntryId != null) 'log': logEntryId,
    if (sourceFingerprint != null) 'fp': sourceFingerprint,
    if (mirrorLogEntryId != null) 'mlog': mirrorLogEntryId,
    if (mirrorFingerprint != null) 'mfp': mirrorFingerprint,
    'upd': updatedAt,
  };

  static WaterEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ts = _asIntOrNull(raw['ts']);
    final day = raw['day'];
    final ml = _asIntOrNull(raw['ml']);
    if (id is! String || id.isEmpty) return null;
    if (ts == null || day is! String || day.length != 10) return null;
    if (ml == null || ml <= 0 || ml > kMaxDrinkMl) return null;
    final log = raw['log'];
    final fp = raw['fp'];
    final mlog = raw['mlog'];
    final mfp = raw['mfp'];
    return WaterEntry(
      id: id,
      timestampMs: ts,
      tabsDay: day,
      amountMl: ml,
      amountSource: _enumByName(
        AmountSource.values,
        raw['src'],
        AmountSource.stated,
      ),
      drinkType: _enumByName(DrinkType.values, raw['type'], DrinkType.water),
      sourceRoute: _enumByName(
        RouteSource.values,
        raw['route'],
        RouteSource.waterScreen,
      ),
      logEntryId: log is String ? log : null,
      sourceFingerprint: fp is String ? fp : null,
      mirrorLogEntryId: mlog is String ? mlog : null,
      mirrorFingerprint: mfp is String ? mfp : null,
      updatedAt: _asIntOrNull(raw['upd']) ?? ts,
    );
  }
}

/// The goal in effect for one Tabs day (D9). [goalMl] null = no goal.
class WaterGoalSnapshot {
  final String tabsDay;
  final int? goalMl;

  const WaterGoalSnapshot({required this.tabsDay, required this.goalMl});
}

/// One Tabs day's derived totals — the shape the server row and the
/// UI both read. Built by summing entries; never stored as a counter.
class WaterDayTotal {
  final String dayKey;

  /// Sum of drinks that count toward the goal (IV excluded, D6).
  final int totalMl;
  final int? goalMl;

  /// Drinks that count toward the goal.
  final int entryCount;

  /// Of [entryCount], how many were counted as an assumed glass (D1).
  final int assumedCount;

  /// Volume (ml) inside [totalMl] that came from assumed entries
  /// (D1) — the server row carries it so the Wrapped assumed-note
  /// trigger (assumed share > half, Juno item 40) can be computed
  /// server-side.
  final int assumedMl;

  const WaterDayTotal({
    required this.dayKey,
    required this.totalMl,
    required this.goalMl,
    required this.entryCount,
    required this.assumedCount,
    required this.assumedMl,
  });

  bool get goalHit => goalMl != null && goalMl! > 0 && totalMl >= goalMl!;

  /// Bottle fill fraction: min(total/goal, 1); 0 with no goal.
  double get fillFraction {
    final g = goalMl;
    if (g == null || g <= 0) return 0;
    final f = totalMl / g;
    return f > 1 ? 1 : (f < 0 ? 0 : f);
  }

  /// Whole percent of goal (not capped), or null with no goal.
  int? get percentOfGoal {
    final g = goalMl;
    if (g == null || g <= 0) return null;
    return (totalMl * 100 / g).round();
  }

  /// The server row (SPEC: POST /api/water/daily-totals).
  Map<String, dynamic> toServerRow() => {
    'day_key': dayKey,
    'total_ml': totalMl,
    'goal_ml': goalMl,
    'goal_hit': goalHit,
    'entry_count': entryCount,
    'assumed_count': assumedCount,
    'assumed_ml': assumedMl,
  };
}

// ── Unit conversion + display formatting (D8: round at display) ───

/// Whole fl oz for [ml] (display only).
int mlToFlOz(int ml) => (ml / kMlPerFlOz).round();

/// Integer ml for a fl oz amount.
int flOzToMl(num oz) => (oz * kMlPerFlOz).round();

/// The amount as a user types it in [unit]: ml for ml/L, fl oz for oz.
int toInputUnit(int ml, WaterUnit unit) =>
    unit == WaterUnit.oz ? mlToFlOz(ml) : ml;

/// Integer ml for a number typed in [unit]'s input form.
int fromInputUnit(num value, WaterUnit unit) =>
    unit == WaterUnit.oz ? flOzToMl(value) : value.round();

/// Unit suffix used beside input fields.
String inputUnitLabel(WaterUnit unit) => unit == WaterUnit.oz ? 'fl oz' : 'ml';

/// Volume for display: "750 ml" / "1.2 L" (ml unit, litres from
/// 1000 ml at one decimal), "25 fl oz" (oz unit).
String formatVolume(int ml, WaterUnit unit) {
  if (unit == WaterUnit.oz) return '${mlToFlOz(ml)} fl oz';
  if (ml < 1000) return '$ml ml';
  final litres = (ml / 100).round() / 10;
  return '${litres.toStringAsFixed(1)} L';
}

/// Short serving-amount label for buttons: "60 ml" / "2 fl oz".
String formatServing(int ml, WaterUnit unit) =>
    unit == WaterUnit.oz ? '${mlToFlOz(ml)} fl oz' : '$ml ml';

/// Gallons for [ml] with up to two decimals, trailing zeros trimmed:
/// "0.26", "0.4", "1", "1.5" (display only).
String _formatGallons(int ml) {
  var s = (ml / kMlPerGallon).toStringAsFixed(2);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s;
}

/// Live conversion hint for an amount typed in [enteredUnit], shown
/// under the amount and goal fields (founder rider, Dec 5, 2026:
/// "if I type in liters, it'll show the gal underneath"). Display
/// only — the canonical stored value stays integer ml (D8); totals,
/// goals and sync never read this. Returns null when there is no
/// useful counterpart to show.
///
/// - ml entry: the fl oz equivalent, or from 1000 ml the litre
///   reading plus the gallon equivalent ("≈ 1.5 L · 0.4 gal").
/// - fl oz entry: the ml equivalent, or from 1000 ml the litre
///   reading, plus the gallon equivalent from a full gallon up.
String? waterConversionHint(int ml, WaterUnit enteredUnit) {
  if (ml <= 0) return null;
  final litres = (ml / 100).round() / 10;
  if (enteredUnit == WaterUnit.ml) {
    if (ml < 1000) {
      final oz = mlToFlOz(ml);
      return oz > 0 ? '≈ $oz fl oz' : null;
    }
    return '≈ ${litres.toStringAsFixed(1)} L · ${_formatGallons(ml)} gal';
  }
  if (ml < 1000) return '≈ $ml ml';
  if (ml >= kMlPerGallon.round()) {
    return '≈ ${litres.toStringAsFixed(1)} L · ${_formatGallons(ml)} gal';
  }
  return '≈ ${litres.toStringAsFixed(1)} L';
}
