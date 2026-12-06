/// Water / Liquid Intake — the Tools screen (SPEC water_screen;
/// ACCEPTANCE "Surfaces", D1, D5, D7, D8, D12).
///
/// Sections: bottle + progress text; daily goal (no suggested number —
/// D7); add a drink (servings + custom); today's entries (edit amount/
/// type, delete with Undo; assumed and IV rows labeled); 7/30-day
/// history bars with each day's goal line; settings (servings, unit,
/// reminders, feature switch). With the feature off, only the switch
/// shows (data is kept).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_reminders.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/water_bottle.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// A drink amount + type chosen in the amount dialog.
class WaterAmountDraft {
  final int amountMl;
  final DrinkType drinkType;
  final bool delete;

  const WaterAmountDraft(this.amountMl, this.drinkType, {this.delete = false});
}

/// Shows a SnackBar with an Undo action (D2 / inventory 26–27).
void showWaterUndoSnackBar(
  ScaffoldMessengerState? messenger,
  String message,
  VoidCallback onUndo,
) {
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: kAppSnackBarDuration,
        persist: false,
        content: Text(message),
        action: SnackBarAction(label: WaterStrings.undo, onPressed: onUndo),
      ),
    );
}

/// Amount (in the display unit) + drink type dialog. With
/// [allowDelete], a Delete action returns a draft with `delete: true`.
Future<WaterAmountDraft?> showWaterAmountDialog(
  BuildContext context, {
  required WaterUnit unit,
  required String title,
  required String confirmLabel,
  int? initialMl,
  DrinkType initialType = DrinkType.water,
  bool allowDelete = false,
}) {
  return showDialog<WaterAmountDraft>(
    context: context,
    builder: (_) => _AmountDialog(
      unit: unit,
      title: title,
      confirmLabel: confirmLabel,
      initialMl: initialMl,
      initialType: initialType,
      allowDelete: allowDelete,
    ),
  );
}

class _AmountDialog extends StatefulWidget {
  final WaterUnit unit;
  final String title;
  final String confirmLabel;
  final int? initialMl;
  final DrinkType initialType;
  final bool allowDelete;

  const _AmountDialog({
    required this.unit,
    required this.title,
    required this.confirmLabel,
    required this.initialMl,
    required this.initialType,
    required this.allowDelete,
  });

  @override
  State<_AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<_AmountDialog> {
  late final TextEditingController _amount = TextEditingController(
    text: widget.initialMl == null
        ? ''
        : '${toInputUnit(widget.initialMl!, widget.unit)}',
  );
  late DrinkType _type = widget.initialType;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  void _confirm() {
    final n = num.tryParse(_amount.text.trim().replaceAll(',', '.'));
    // M16: an UNCHANGED amount field keeps the exact stored ml and
    // its amount source — the preloaded text is a rounded display
    // conversion (250 ml shows as "8" fl oz), so converting it back
    // would corrupt the amount (237 ml) and re-source it as stated.
    // Only a user-changed value converts.
    final initial = widget.initialMl;
    if (initial != null &&
        n != null &&
        n == toInputUnit(initial, widget.unit)) {
      Navigator.of(context).pop(WaterAmountDraft(initial, _type));
      return;
    }
    final ml = n == null ? null : fromInputUnit(n, widget.unit);
    if (ml == null || ml <= 0 || ml > kMaxDrinkMl) {
      setState(() => _error = WaterStrings.amountInvalid);
      return;
    }
    Navigator.of(context).pop(WaterAmountDraft(ml, _type));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NotelColors.surface,
      title: Text(
        widget.title,
        style: TextStyle(color: NotelColors.textPrimary),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('water-amount-field'),
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
            ],
            style: TextStyle(color: NotelColors.textPrimary),
            decoration: InputDecoration(
              labelText: WaterStrings.amountLabel,
              suffixText: inputUnitLabel(widget.unit),
              errorText: _error,
            ),
            onSubmitted: (_) => _confirm(),
          ),
          // Live conversion hint (founder rider, Dec 5, 2026):
          // the counterpart-unit equivalent of the typed amount,
          // display only — the stored value stays integer ml.
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _amount,
            builder: (context, _, _) {
              final n = num.tryParse(
                _amount.text.trim().replaceAll(',', '.'),
              );
              final hint = (n == null || n <= 0)
                  ? null
                  : waterConversionHint(
                      fromInputUnit(n, widget.unit),
                      widget.unit,
                    );
              if (hint == null) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    hint,
                    key: const ValueKey('water-amount-conversion'),
                    style: TextStyle(
                      fontSize: 12,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<DrinkType>(
            key: const ValueKey('water-type-field'),
            initialValue: _type,
            dropdownColor: NotelColors.surfaceHigh,
            decoration: const InputDecoration(
              labelText: WaterStrings.drinkTypeLabel,
            ),
            style: TextStyle(color: NotelColors.textPrimary),
            items: [
              for (final t in DrinkType.values)
                DropdownMenuItem(
                  value: t,
                  child: Text(WaterStrings.drinkType(t)),
                ),
            ],
            onChanged: (t) => setState(() => _type = t ?? _type),
          ),
        ],
      ),
      actions: [
        if (widget.allowDelete)
          TextButton(
            onPressed: () => Navigator.of(
              context,
            ).pop(WaterAmountDraft(widget.initialMl ?? 0, _type, delete: true)),
            child: Text(
              WaterStrings.delete,
              style: TextStyle(color: NotelColors.error),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text(WaterStrings.cancel),
        ),
        TextButton(
          key: const ValueKey('water-amount-confirm'),
          onPressed: _confirm,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class WaterScreen extends StatefulWidget {
  final WaterStore? store;

  /// Notification surface for the reminder toggle (tests inject).
  final ReminderNotificationService? notifications;

  const WaterScreen({super.key, this.store, this.notifications});

  @override
  State<WaterScreen> createState() => _WaterScreenState();
}

class _WaterScreenState extends State<WaterScreen> {
  WaterStore get _store => widget.store ?? WaterStore.instance;
  late final ReminderNotificationService _notifications =
      widget.notifications ?? LocalReminderNotificationService();

  final TextEditingController _goal = TextEditingController();
  String? _goalError;
  int _historyDays = 30;
  bool _reminderBusy = false;

  /// M16: the goal text as loaded from the store, and the exact ml
  /// it stands for. Saving the field UNCHANGED keeps that ml (the
  /// loaded text is a rounded display conversion).
  String _goalLoadedText = '';
  int? _goalLoadedMl;

  @override
  void initState() {
    super.initState();
    _syncGoalField();
  }

  void _syncGoalField() {
    final g = _store.todayGoal;
    _goal.text = g == null ? '' : '${toInputUnit(g, _store.displayUnit)}';
    _goalLoadedText = _goal.text;
    _goalLoadedMl = g;
  }

  @override
  void dispose() {
    _goal.dispose();
    super.dispose();
  }

  TextStyle get _heading => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.6,
    color: NotelColors.textSecondary,
  );

  Widget _card({required Widget child, Key? key}) => Container(
    key: key,
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: NotelColors.cardBorder),
    ),
    // The cards hold ListTiles (the switches): they need a Material
    // ancestor inside the DecoratedBox, or their background/ink is
    // hidden (and debug builds assert on it).
    child: Material(type: MaterialType.transparency, child: child),
  );

  void _showError(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text(message)));
  }

  // ── Actions ─────────────────────────────────────────────────────

  Future<void> _saveGoal() async {
    final text = _goal.text.trim();
    if (text.isEmpty) {
      setState(() => _goalError = null);
      _goalLoadedText = '';
      _goalLoadedMl = null;
      await _store.setGoal(null);
      return;
    }
    // M16: unchanged field → keep the exact stored goal.
    if (text == _goalLoadedText && _goalLoadedMl != null) {
      setState(() => _goalError = null);
      FocusScope.of(context).unfocus();
      return;
    }
    final n = num.tryParse(text.replaceAll(',', '.'));
    final ml = n == null ? null : fromInputUnit(n, _store.displayUnit);
    if (ml == null || ml <= 0 || ml > kMaxGoalMl) {
      setState(() => _goalError = WaterStrings.goalInvalid);
      return;
    }
    setState(() => _goalError = null);
    FocusScope.of(context).unfocus();
    _goalLoadedText = text;
    _goalLoadedMl = ml;
    await _store.setGoal(ml);
  }

  Future<void> _addServing(int ml) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final entry = await _store.addEntry(
      amountMl: ml,
      drinkType: DrinkType.water,
      amountSource: AmountSource.serving,
      route: RouteSource.waterScreen,
    );
    showWaterUndoSnackBar(
      messenger,
      WaterStrings.drinkAdded,
      () => unawaited(_store.deleteEntry(entry.id)),
    );
  }

  Future<void> _addCustom() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final draft = await showWaterAmountDialog(
      context,
      unit: _store.displayUnit,
      title: WaterStrings.customAmount,
      confirmLabel: WaterStrings.add,
    );
    if (draft == null) return;
    final entry = await _store.addEntry(
      amountMl: draft.amountMl,
      drinkType: draft.drinkType,
      amountSource: AmountSource.stated,
      route: RouteSource.waterScreen,
    );
    showWaterUndoSnackBar(
      messenger,
      WaterStrings.drinkAdded,
      () => unawaited(_store.deleteEntry(entry.id)),
    );
  }

  Future<void> _editEntry(WaterEntry e) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final draft = await showWaterAmountDialog(
      context,
      unit: _store.displayUnit,
      title: WaterStrings.editDrinkTitle,
      confirmLabel: WaterStrings.save,
      initialMl: e.amountMl,
      initialType: e.drinkType,
      allowDelete: true,
    );
    if (draft == null) return;
    if (draft.delete) {
      final removed = await _store.deleteEntry(e.id);
      if (removed == null) return;
      showWaterUndoSnackBar(
        messenger,
        WaterStrings.drinkRemoved,
        () => unawaited(_store.restoreEntry(removed)),
      );
      return;
    }
    await _store.updateEntry(
      e.id,
      amountMl: draft.amountMl,
      drinkType: draft.drinkType,
    );
  }

  Future<void> _setReminderEnabled(bool on) async {
    if (_reminderBusy) return;
    final current = _store.settings.reminder;
    if (!on) {
      await _store.setReminder(current.copyWith(enabled: false));
      await _rearmVisibly();
      return;
    }
    setState(() => _reminderBusy = true);
    try {
      bool granted;
      try {
        // Guarded: a request that never returns must not wedge the
        // toggle (house rule) — time out and fail visibly.
        granted = await _notifications.requestNotificationsPermission().timeout(
          const Duration(seconds: 30),
        );
      } on TimeoutException {
        _showError(WaterStrings.reminderScheduleFailed('PERMISSION_TIMEOUT'));
        return;
      } catch (_) {
        _showError(WaterStrings.reminderScheduleFailed('PERMISSION_FAILED'));
        return;
      }
      if (!granted) {
        _showError(WaterStrings.reminderPermissionDenied);
        return;
      }
      await _store.setReminder(current.copyWith(enabled: true));
      await _rearmVisibly();
    } finally {
      if (mounted) setState(() => _reminderBusy = false);
    }
  }

  Future<void> _updateReminder(WaterReminderSettings next) async {
    await _store.setReminder(next);
    await _rearmVisibly();
  }

  /// Re-arms now so a scheduling failure is shown on this screen
  /// (the background re-arm stays silent).
  Future<void> _rearmVisibly() async {
    try {
      await WaterReminders(
        store: _store,
        notifications: _notifications,
      ).rearm();
    } on NotificationServiceException catch (e) {
      _showError(WaterStrings.reminderScheduleFailed(e.code));
    } catch (_) {
      _showError(WaterStrings.reminderScheduleFailed('SCHEDULE_FAILED'));
    }
  }

  Future<void> _pickWindowEdge({required bool start}) async {
    final r = _store.settings.reminder;
    final minutes = start ? r.windowStartMinutes : r.windowEndMinutes;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
      helpText: start
          ? WaterStrings.windowStartLabel
          : WaterStrings.windowEndLabel,
    );
    if (picked == null) return;
    final m = picked.hour * 60 + picked.minute;
    await _updateReminder(
      start
          ? r.copyWith(windowStartMinutes: m)
          : r.copyWith(windowEndMinutes: m),
    );
  }

  // ── Build ───────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          WaterStrings.screenTitle,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          final on = _store.featureEnabled;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: on
                ? [
                    _bottleCard(),
                    _goalCard(),
                    _addCard(),
                    _todayCard(),
                    _historyCard(),
                    _settingsCard(),
                  ]
                : [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        WaterStrings.trackingOff,
                        style: TextStyle(
                          fontSize: 15,
                          color: NotelColors.textSecondary,
                        ),
                      ),
                    ),
                    _featureSwitchCard(),
                  ],
          );
        },
      ),
    );
  }

  Widget _bottleCard() {
    return _card(
      key: const ValueKey('water-bottle-card'),
      child: WaterBottle(day: _store.today, unit: _store.displayUnit),
    );
  }

  Widget _goalCard() {
    final unit = _store.displayUnit;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(WaterStrings.goalHeading.toUpperCase(), style: _heading),
          const SizedBox(height: 6),
          Text(
            WaterStrings.goalHelper,
            style: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('water-goal-field'),
                      controller: _goal,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                      ],
                      style: TextStyle(color: NotelColors.textPrimary),
                      decoration: InputDecoration(
                        hintText: WaterStrings.goalHint,
                        suffixText: inputUnitLabel(unit),
                        errorText: _goalError,
                      ),
                      onSubmitted: (_) => unawaited(_saveGoal()),
                    ),
                    // Live conversion hint, same as the amount
                    // dialog (founder rider, Dec 5, 2026).
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _goal,
                      builder: (context, _, _) {
                        final n = num.tryParse(
                          _goal.text.trim().replaceAll(',', '.'),
                        );
                        final hint = (n == null || n <= 0)
                            ? null
                            : waterConversionHint(
                                fromInputUnit(n, unit),
                                unit,
                              );
                        if (hint == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            hint,
                            key: const ValueKey('water-goal-conversion'),
                            style: TextStyle(
                              fontSize: 12,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: FilledButton(
                  key: const ValueKey('water-goal-save'),
                  style: FilledButton.styleFrom(
                    backgroundColor: NotelColors.primary,
                    foregroundColor: NotelColors.onPrimary,
                  ),
                  onPressed: () => unawaited(_saveGoal()),
                  child: const Text(WaterStrings.goalSave),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _addCard() {
    final s = _store.servings;
    final unit = _store.displayUnit;
    Widget serving(String label, int ml) => Expanded(
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: NotelColors.textPrimary,
          side: BorderSide(color: NotelColors.cardBorder),
          padding: const EdgeInsets.symmetric(vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: () => unawaited(_addServing(ml)),
        child: Column(
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(
              formatServing(ml, unit),
              style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
            ),
          ],
        ),
      ),
    );
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(WaterStrings.addHeading.toUpperCase(), style: _heading),
          const SizedBox(height: 10),
          Row(
            children: [
              serving(WaterStrings.sip, s.sipMl),
              const SizedBox(width: 8),
              serving(WaterStrings.glass, s.glassMl),
              const SizedBox(width: 8),
              serving(WaterStrings.bottle, s.bottleMl),
            ],
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => unawaited(_addCustom()),
            child: Text(
              WaterStrings.customAmount,
              style: TextStyle(color: NotelColors.primary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _todayCard() {
    final entries = _store.entriesForDay(_store.todayKey).reversed.toList();
    final unit = _store.displayUnit;
    final loc = MaterialLocalizations.of(context);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(WaterStrings.todayHeading.toUpperCase(), style: _heading),
          const SizedBox(height: 8),
          if (entries.isEmpty)
            Text(
              WaterStrings.emptyToday,
              style: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
            ),
          for (final e in entries)
            InkWell(
              key: ValueKey('water-entry-${e.id}'),
              onTap: () => unawaited(_editEntry(e)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 72,
                      child: Text(
                        loc.formatTimeOfDay(
                          TimeOfDay.fromDateTime(
                            DateTime.fromMillisecondsSinceEpoch(e.timestampMs),
                          ),
                        ),
                        style: TextStyle(
                          fontSize: 13,
                          color: NotelColors.textSecondary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${WaterStrings.drinkType(e.drinkType)} · '
                            '${formatVolume(e.amountMl, unit)}',
                            style: TextStyle(
                              fontSize: 15,
                              color: NotelColors.textPrimary,
                            ),
                          ),
                          if (e.drinkType == DrinkType.ivFluids)
                            Text(
                              WaterStrings.ivRow,
                              style: TextStyle(
                                fontSize: 12,
                                color: NotelColors.textSecondary,
                              ),
                            )
                          else if (e.isAssumed)
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    WaterStrings.assumedChip,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: NotelColors.textSecondary,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => unawaited(_editEntry(e)),
                                  child: Text(
                                    WaterStrings.assumedEdit,
                                    style: TextStyle(
                                      color: NotelColors.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _historyCard() {
    final days = _store.history(_historyDays);
    final unit = _store.displayUnit;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                value: 7,
                label: Text(WaterStrings.history7Heading),
              ),
              ButtonSegment(
                value: 30,
                label: Text(WaterStrings.history30Heading),
              ),
            ],
            selected: {_historyDays},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _historyDays = s.first),
          ),
          const SizedBox(height: 12),
          Semantics(
            label: [
              for (final d in days)
                if (d.entryCount > 0 || d.goalMl != null)
                  WaterStrings.historyDaySemantics(d.dayKey, d, unit),
            ].join('\n'),
            child: ExcludeSemantics(
              child: SizedBox(
                height: 120,
                child: CustomPaint(
                  painter: WaterHistoryPainter(
                    days: days,
                    bar: NotelColors.info,
                    goalLine: NotelColors.textSecondary,
                    baseline: NotelColors.cardBorder,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _servingField(String label, int ml, void Function(int) commit) {
    final unit = _store.displayUnit;
    return Expanded(
      child: _CommitNumberField(
        key: ValueKey('water-serving-$label-${unit.name}'),
        label: label,
        initial: toInputUnit(ml, unit),
        suffix: inputUnitLabel(unit),
        onCommit: (n) {
          final v = fromInputUnit(n, unit);
          if (v > 0 && v <= kMaxDrinkMl) commit(v);
        },
      ),
    );
  }

  Widget _settingsCard() {
    final st = _store.settings;
    final r = st.reminder;
    final loc = MaterialLocalizations.of(context);
    String hm(int m) =>
        loc.formatTimeOfDay(TimeOfDay(hour: m ~/ 60, minute: m % 60));
    final labelStyle = TextStyle(fontSize: 15, color: NotelColors.textPrimary);
    return Column(
      children: [
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(WaterStrings.servingsHeading.toUpperCase(), style: _heading),
              const SizedBox(height: 10),
              Row(
                children: [
                  _servingField(
                    WaterStrings.sip,
                    st.servings.sipMl,
                    (v) => unawaited(
                      _store.setServings(st.servings.copyWith(sipMl: v)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _servingField(
                    WaterStrings.glass,
                    st.servings.glassMl,
                    (v) => unawaited(
                      _store.setServings(st.servings.copyWith(glassMl: v)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _servingField(
                    WaterStrings.bottle,
                    st.servings.bottleMl,
                    (v) => unawaited(
                      _store.setServings(st.servings.copyWith(bottleMl: v)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(WaterStrings.unitsLabel.toUpperCase(), style: _heading),
              const SizedBox(height: 8),
              SegmentedButton<WaterUnit>(
                segments: const [
                  ButtonSegment(
                    value: WaterUnit.ml,
                    label: Text(WaterStrings.unitMl),
                  ),
                  ButtonSegment(
                    value: WaterUnit.oz,
                    label: Text(WaterStrings.unitOz),
                  ),
                ],
                selected: {st.displayUnit},
                showSelectedIcon: false,
                onSelectionChanged: (s) async {
                  await _store.setDisplayUnit(s.first);
                  if (mounted) setState(_syncGoalField);
                },
              ),
            ],
          ),
        ),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                WaterStrings.remindersHeading.toUpperCase(),
                style: _heading,
              ),
              SwitchListTile(
                key: const ValueKey('water-reminder-switch'),
                contentPadding: EdgeInsets.zero,
                title: Text(WaterStrings.reminderToggle, style: labelStyle),
                value: r.enabled,
                activeThumbColor: NotelColors.primary,
                onChanged: _reminderBusy
                    ? null
                    : (v) => unawaited(_setReminderEnabled(v)),
              ),
              if (r.enabled) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        WaterStrings.reminderAfter,
                        style: labelStyle,
                      ),
                    ),
                    DropdownButton<int>(
                      value: r.intervalHours,
                      dropdownColor: NotelColors.surfaceHigh,
                      style: labelStyle,
                      items: [
                        for (final h in WaterReminderSettings.intervalChoices)
                          DropdownMenuItem(
                            value: h,
                            child: Text(WaterStrings.reminderHours(h)),
                          ),
                      ],
                      onChanged: (h) {
                        if (h != null) {
                          unawaited(
                            _updateReminder(r.copyWith(intervalHours: h)),
                          );
                        }
                      },
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        WaterStrings.reminderBetween,
                        style: labelStyle,
                      ),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_pickWindowEdge(start: true)),
                      child: Text(hm(r.windowStartMinutes)),
                    ),
                    Text(WaterStrings.reminderBetweenAnd, style: labelStyle),
                    TextButton(
                      onPressed: () => unawaited(_pickWindowEdge(start: false)),
                      child: Text(hm(r.windowEndMinutes)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        _featureSwitchCard(),
      ],
    );
  }

  Widget _featureSwitchCard() {
    return _card(
      child: SwitchListTile(
        key: const ValueKey('water-feature-switch'),
        contentPadding: EdgeInsets.zero,
        title: Text(
          WaterStrings.featureSwitch,
          style: TextStyle(fontSize: 15, color: NotelColors.textPrimary),
        ),
        value: _store.settings.featureOn,
        activeThumbColor: NotelColors.primary,
        onChanged: (v) async {
          await _store.setFeatureOn(v);
          await _rearmVisibly(); // off → cancels the pending reminder
        },
      ),
    );
  }
}

/// A number field that commits on submit or focus loss.
class _CommitNumberField extends StatefulWidget {
  final String label;
  final int initial;
  final String suffix;
  final void Function(num) onCommit;

  const _CommitNumberField({
    super.key,
    required this.label,
    required this.initial,
    required this.suffix,
    required this.onCommit,
  });

  @override
  State<_CommitNumberField> createState() => _CommitNumberFieldState();
}

class _CommitNumberFieldState extends State<_CommitNumberField> {
  late final TextEditingController _c = TextEditingController(
    text: '${widget.initial}',
  );
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(_CommitNumberField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && old.initial != widget.initial) {
      _c.text = '${widget.initial}';
    }
  }

  void _commit() {
    final n = num.tryParse(_c.text.trim().replaceAll(',', '.'));
    // M16: an unchanged value is not re-committed — the field shows
    // a rounded display conversion of the stored ml, and converting
    // it back would corrupt the stored amount.
    if (n != null && n > 0 && n != widget.initial) {
      widget.onCommit(n);
    } else {
      _c.text = '${widget.initial}';
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _focus,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      style: TextStyle(color: NotelColors.textPrimary),
      decoration: InputDecoration(
        labelText: widget.label,
        suffixText: widget.suffix,
      ),
      onSubmitted: (_) => _commit(),
    );
  }
}

/// History bars: one bar per day (total), a short goal line over each
/// day that had a goal in effect (that day's snapshot, D9).
class WaterHistoryPainter extends CustomPainter {
  final List<WaterDayTotal> days;
  final Color bar;
  final Color goalLine;
  final Color baseline;

  const WaterHistoryPainter({
    required this.days,
    required this.bar,
    required this.goalLine,
    required this.baseline,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (days.isEmpty) return;
    var maxMl = 1;
    for (final d in days) {
      if (d.totalMl > maxMl) maxMl = d.totalMl;
      final g = d.goalMl;
      if (g != null && g > maxMl) maxMl = g;
    }
    final slot = size.width / days.length;
    final barW = slot * 0.6;
    double y(int ml) => size.height - (ml / maxMl) * size.height;
    final barPaint = Paint()..color = bar;
    final goalPaint = Paint()
      ..color = goalLine
      ..strokeWidth = 2;
    for (var i = 0; i < days.length; i++) {
      final d = days[i];
      final left = i * slot + (slot - barW) / 2;
      if (d.totalMl > 0) {
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTRB(left, y(d.totalMl), left + barW, size.height),
            topLeft: const Radius.circular(3),
            topRight: const Radius.circular(3),
          ),
          barPaint,
        );
      }
      final g = d.goalMl;
      if (g != null) {
        final gy = y(g);
        canvas.drawLine(
          Offset(i * slot + 1, gy),
          Offset((i + 1) * slot - 1, gy),
          goalPaint,
        );
      }
    }
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, size.height),
      Paint()
        ..color = baseline
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(WaterHistoryPainter old) => true;
}
