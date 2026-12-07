/// Water / Liquid Intake — every user-facing string in ONE place, for
/// the binding Juno pass (labs_strings.dart precedent). A Juno ruling
/// is applied by editing this file only.
///
/// Tags:
/// - `[inv N]` — verbatim from JUNO-STRING-INVENTORY.md item N
///   (draft for ruling).
/// - `[not-inv]` — needed by the UI but NOT in the inventory; drafted
///   by the implementing lane and listed in the handoff for Juno.
/// - `[D6]` — a drink-type name taken from ACCEPTANCE D6.
///
/// Posture (inventory header): plain factual copy; never prescribes
/// an amount, never interprets, never praises or scolds; no dev
/// language.
library;

import 'package:tabs_lab/src/data/water_models.dart';

abstract final class WaterStrings {
  // ── Tools tile ──────────────────────────────────────────────────
  static const String tileTitle = 'Water'; // [inv 1]
  static const String tileDescription =
      'Log drinks, set a daily goal'; // [inv 2, Juno REWRITE]

  // ── Water screen ────────────────────────────────────────────────
  static const String screenTitle = 'Water'; // [inv 3]

  /// [inv 4] "1.2 L of 2.0 L · 60%" / at goal exactly (Juno
  /// clarification, mini-pass ruling b): "2.0 L of 2.0 L · 100% ·
  /// Goal reached" — the label JOINS the percent shape; [inv 7]
  /// "2.3 L of 2.0 L · Goal reached" (label REPLACES the percent)
  /// applies only OVER goal / [inv 5] "1.2 L today".
  static String screenProgress(WaterDayTotal day, WaterUnit unit) {
    final total = formatVolume(day.totalMl, unit);
    final goal = day.goalMl;
    if (goal == null || goal <= 0) return '$total today'; // [inv 5]
    final goalText = formatVolume(goal, unit);
    if (day.totalMl > goal) {
      return '$total of $goalText · $goalReached'; // [inv 7]
    }
    if (day.goalHit) {
      return '$total of $goalText · ${day.percentOfGoal}% · $goalReached';
    }
    return '$total of $goalText · ${day.percentOfGoal}%'; // [inv 4]
  }

  static const String goalReached = 'Goal reached'; // [inv 6]
  static const String goalHeading = 'Daily goal'; // [inv 8]
  static const String goalHelper =
      'Tabs does not suggest an amount. Enter a number you choose. '
      'You can change it at any time.'; // [inv 9, Juno REWRITE]
  static const String goalHint = 'Goal'; // [inv 10]
  static const String goalSave = 'Save'; // [M2]
  static const String goalInvalid =
      'Enter a valid number above zero.'; // [mini-pass REWRITE]

  static const String addHeading = 'Add a drink'; // [inv 11]
  static const String sip = 'Sip'; // [inv 12]
  static const String glass = 'Glass'; // [inv 12]
  static const String bottle = 'Bottle'; // [inv 12]
  static const String customAmount = 'Custom amount'; // [inv 13]

  static const String todayHeading = 'Today'; // [inv 14]
  static const String assumedChip =
      'Counted as 1 Glass (assumed)'; // [inv 15, Juno REWRITE]
  static const String assumedEdit = 'Edit'; // [inv 15]
  static const String ivRow =
      'IV fluids · Not counted in your total'; // [inv 16, Juno REWRITE]

  static const String history30Heading = 'Last 30 days'; // [inv 17]
  static const String history7Heading = 'Last 7 days'; // [not-inv]

  static const String emptyToday =
      'No drinks logged yet. Add one here, tap a serving in the Daily '
      'Summary, or write it in a log, like “had a glass of '
      'water.”'; // [inv 18, Juno REWRITE]

  static const String servingsHeading = 'Serving sizes'; // [inv 19]
  static const String unitsLabel = 'Units'; // [inv 20]
  static const String unitMl = 'ml / L'; // [inv 20]
  static const String unitOz = 'fl oz'; // [inv 20]
  static const String remindersHeading = 'Reminders'; // [inv 21]
  static const String reminderToggle =
      'Remind me when no drink is logged'; // [inv 22, Juno REWRITE]
  static const String reminderAfter = 'After'; // [inv 23]
  static String reminderHours(int h) => '$h hours'; // [inv 23]
  static const String reminderBetween = 'Between'; // [inv 24]
  static const String reminderBetweenAnd = 'and'; // [inv 24]
  static const String windowStartLabel = 'Start'; // [M3]
  static const String windowEndLabel = 'End'; // [M3]
  static const String featureSwitch = 'Water tracking'; // [inv 25]
  static const String trackingOff = 'Water tracking is off.'; // [M7]

  static const String delete = 'Delete'; // [inv 26]
  static const String drinkRemoved = 'Drink removed'; // [inv 26]
  static const String drinkAdded = 'Drink added'; // [inv 27]
  static const String undo = 'Undo'; // [inv 26/27]

  // Custom-amount / edit dialogs.
  static const String amountLabel = 'Amount'; // [M2]
  static const String drinkTypeLabel = 'Drink'; // [mini-pass FINAL]
  static const String add = 'Add'; // [M2]
  static const String save = 'Save'; // [M2]
  static const String cancel = 'Cancel'; // [M2]
  static const String editDrinkTitle = 'Edit drink'; // [mini-pass FINAL]
  static const String amountInvalid =
      'Enter a valid amount above zero.'; // [mini-pass REWRITE]

  // Failure surfaces (house rule: failures are visible, with a code).
  static const String reminderPermissionDenied =
      'Notifications are off for Tabs, so reminders can’t '
      'show.'; // [mini-pass REWRITE — no code: a settings state,
  // not an error]
  static String reminderScheduleFailed(String code) =>
      'Couldn’t set the reminder. [$code]'; // [mini-pass FINAL]

  /// Drink type names (ACCEPTANCE D6).
  static String drinkType(DrinkType t) => switch (t) {
    DrinkType.water => 'Water', // [D6]
    DrinkType.electrolyte => 'Electrolyte', // [D6]
    DrinkType.coffeeTea => 'Coffee/Tea', // [D6]
    DrinkType.juiceSoda => 'Juice/Soda', // [D6]
    DrinkType.milk => 'Milk', // [D6]
    DrinkType.other => 'Other', // [D6]
    DrinkType.ivFluids => 'IV fluids', // [inv 16]
  };

  /// Accessibility label for one history bar day — [M8] rules the
  /// exact shape: `<date> · <total> of <goal>` with a goal,
  /// `<date> · <total>` without. No other wording (no percent, no
  /// "Goal reached", no "today").
  static String historyDaySemantics(
    String dayKey,
    WaterDayTotal day,
    WaterUnit unit,
  ) {
    final total = formatVolume(day.totalMl, unit);
    final goal = day.goalMl;
    if (goal == null || goal <= 0) return '$dayKey · $total'; // [M8]
    return '$dayKey · $total of ${formatVolume(goal, unit)}'; // [M8]
  }

  // ── Daily Summary water row ─────────────────────────────────────
  static const String rowLabel = 'Water'; // [inv 28]

  /// [inv 29, Juno REWRITE] "750 ml of 2.0 L · 38%" /
  /// [inv 30] "750 ml today" / [inv 31] "Nothing logged yet"
  /// (goal set, nothing logged) / [M5] at or over goal the
  /// percent is replaced by "Goal reached".
  static String rowProgress(WaterDayTotal day, WaterUnit unit) {
    final goal = day.goalMl;
    final total = formatVolume(day.totalMl, unit);
    if (goal == null || goal <= 0) return '$total today'; // [inv 30]
    if (day.entryCount == 0) return 'Nothing logged yet'; // [inv 31]
    final goalText = formatVolume(goal, unit);
    if (day.goalHit) return '$total of $goalText · $goalReached'; // [M5]
    return '$total of $goalText · ${day.percentOfGoal}%'; // [inv 29]
  }

  // ── Reminder notification ───────────────────────────────────────
  static const String reminderTitle = 'Water'; // [inv 33]
  static String reminderBody(int hours) =>
      'No drinks logged in the last $hours hours.'; // [inv 34]

  /// Android notification channel name (shown in system settings).
  static const String reminderChannelName =
      'Water reminders'; // [mini-pass FINAL]

  // ── Log mirror (Dec 5, 2026; JUNO-STRING-PASS.md in
  // build-water-log-mirror — all FINAL/REWRITE finals) ───────────

  /// The reserved chip tag on every mirrored log entry. [Juno 1
  /// FINAL]
  static const String mirrorTag = 'Water log';

  /// [Juno 2a FINAL] A named serving of water: the serving word
  /// carries the amount, no number is shown. [servingWord] is
  /// 'sip' / 'glass' / 'bottle'.
  static String mirrorServedWater(String servingWord) =>
      'Drank a $servingWord of water';

  /// [Juno 2e FINAL] An assumed glass: "(assumed)" is never
  /// dropped and no numeric amount is ever added.
  static const String mirrorAssumedWater =
      'Drank a glass of water (assumed)';

  /// [Juno 2b FINAL / 2c REWRITE] A stated amount of a drink:
  /// "Drank 750 ml of water". [noun] is the per-type drink noun
  /// (see mirrorDrinkNoun); [amount] renders through formatVolume
  /// in the user's display unit — the ONLY amount rendering.
  static String mirrorDrank(String amount, String noun) =>
      'Drank $amount of $noun';

  /// [Juno 2d REWRITE] IV fluids are received, never drank.
  static String mirrorIvFluids(String amount) =>
      'Received $amount of IV fluids';

  /// The drink noun for the mirror body shapes (Juno 2c). These
  /// are prose nouns, deliberately NOT the D6 chip labels (the
  /// chips keep the exact D6 spellings).
  static String mirrorDrinkNoun(DrinkType t) => switch (t) {
    DrinkType.water => 'water',
    DrinkType.electrolyte => 'electrolyte drink',
    DrinkType.coffeeTea => 'coffee/tea',
    DrinkType.juiceSoda => 'juice/soda',
    DrinkType.milk => 'milk',
    DrinkType.other => 'other drink',
    DrinkType.ivFluids => 'IV fluids',
  };

  /// [Juno 3 REWRITE] The History detail-dialog note on a mirrored
  /// entry: managed-on wording, true for every route (a quick-add
  /// mirror did not "come from" the Water screen).
  static const String mirrorManagedNote =
      'This entry is managed on the Water screen. To change it, '
      'open Tools, then Water.';
}
