/// Water / Liquid Intake — the Tools screen (SPEC water_screen;
/// ACCEPTANCE "Surfaces", D1, D5, D7, D8, D12).
///
/// Sections: bottle + progress text; daily goal (no suggested number —
/// D7); add a drink (servings + custom); today's entries (edit amount/
/// type, delete with Undo; assumed and IV rows labeled); 7/30-day
/// history bars with each day's goal line; settings (servings, unit,
/// reminders). Founder amendment (Dec 6, 2026): there is no tracking
/// toggle — a goal in effect is the switch. With no goal, only the
/// off note and the goal card show (data is kept).
///
/// Mock B recomposition (Dec 6, 2026 — founder pick, decision record
/// 2026-12-06-water-screen-design-b.md; package
/// ~/workspace/build-water-screen-b): the sections above are composed
/// in Home's Premium Finish language — a round-glass header, glass
/// cards (NotelGlass, 18px radii), the summary card rhyming with
/// Home's Today Summary (bottle + total + the finish-line track with
/// the flag recast as a glowing droplet), an inline custom-amount
/// row with the gradient Add button and an in-card Undo row, and the
/// goal card in Weekly Snapshot's title-plus-select-row shape (the
/// select row opens the goal editor dialog). Behavior, strings, and
/// data paths are the shipped ones; only composition and finish
/// changed.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_reminders.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/water_bottle.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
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

  // Mock B composition state: the list's scroll controller, the
  // anchors the header gear / goal-card history button scroll to,
  // the inline custom-amount field, and the in-card Undo row (the
  // most recent add made on THIS screen).
  final ScrollController _scroll = ScrollController();
  final GlobalKey _settingsKey = GlobalKey();
  final GlobalKey _historyKey = GlobalKey();
  final TextEditingController _customAmount = TextEditingController();
  bool _customTouched = false;
  String? _lastAddedId;
  String? _lastAddedDetail;

  /// M16: the goal text as loaded from the store, and the exact ml
  /// it stands for. Saving the field UNCHANGED keeps that ml (the
  /// loaded text is a rounded display conversion).
  String _goalLoadedText = '';
  int? _goalLoadedMl;

  @override
  void initState() {
    super.initState();
    _syncGoalField();
    _customAmount.text =
        '${toInputUnit(_store.servings.glassMl, _store.displayUnit)}';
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
    _customAmount.dispose();
    _scroll.dispose();
    super.dispose();
  }

  TextStyle get _heading => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.6,
    color: NotelColors.textSecondary,
  );

  /// Mock B card: the shared NotelGlass finish (dark) / the flat
  /// pre-finish construction (light, D-1), 18px radius, mock
  /// margins (9px top) and padding (12 vertical, 16 horizontal).
  Widget _card({required Widget child, Key? key}) => Container(
    key: key,
    margin: const EdgeInsets.only(top: 9),
    decoration: NotelGlass.decoration(
      radius: 18,
      lightFallback: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NotelColors.cardBorder),
      ),
    ),
    child: CustomPaint(
      foregroundPainter: NotelGlass.rimPainter(18),
      // The cards hold ListTiles (the switches): they need a Material
      // ancestor inside the DecoratedBox, or their background/ink is
      // hidden (and debug builds assert on it).
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: child,
        ),
      ),
    ),
  );

  /// A card title in the mock's shape: 20px icon with the Home
  /// title-icon glow, 16px w700 text, an optional end widget.
  Widget _cardTitle({
    required Widget icon,
    required String text,
    Widget? end,
  }) {
    return SizedBox(
      height: 22,
      child: Row(
        children: [
          icon,
          const SizedBox(width: 9),
          Text(
            text,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: NotelColors.textPrimary,
            ),
          ),
          if (end != null) ...[const Spacer(), end],
        ],
      ),
    );
  }

  /// The Home finish title-icon treatment (Today Summary card):
  /// the glyph over a blurred copy of itself in the same hue.
  Widget _glowIcon(IconData glyph, Color color, {double size = 20}) {
    return Stack(
      children: [
        ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: 2.2, sigmaY: 2.2),
          child: Icon(glyph, size: size, color: color.withValues(alpha: 0.5)),
        ),
        Icon(glyph, size: size, color: color),
      ],
    );
  }

  /// The mock's inset row construction (custom-amount row, goal
  /// select row): dark inset fill, hairline border, 11px radius.
  BoxDecoration get _insetDecoration => BoxDecoration(
    color: NotelGlass.isActive
        ? Colors.black.withValues(alpha: 0.28)
        : NotelColors.surfaceHigh,
    border: Border.all(
      color: NotelGlass.isActive
          ? const Color(0xFF302E3A)
          : NotelColors.fieldBorderIdle,
    ),
    borderRadius: BorderRadius.circular(11),
  );

  /// Scrolls a section into view. The list is lazy: a section
  /// far below the fold may not be built yet, so when its key
  /// has no context the list is scrolled toward the bottom
  /// (building as it goes) until the section exists, then the
  /// precise ensureVisible runs.
  Future<void> _scrollTo(GlobalKey key) async {
    final reduced = animationsDisabled(context);
    final duration = reduced
        ? Duration.zero
        : const Duration(milliseconds: 300);
    for (var pass = 0; pass < 5; pass++) {
      final target = key.currentContext;
      if (target != null && target.mounted) {
        Scrollable.ensureVisible(
          target,
          duration: duration,
          curve: Curves.easeInOut,
          alignment: 0.05,
        );
        return;
      }
      if (!_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      if (_scroll.position.pixels >= max) return;
      await _scroll.animateTo(max, duration: duration, curve: Curves.easeInOut);
      if (!mounted) return;
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text(message)));
  }

  // ── Actions ─────────────────────────────────────────────────────

  /// Parses the goal field: (ml, true) to save, (null, true) for
  /// an emptied field (clear the goal), (_, false) on an invalid
  /// value with [_goalError] set. M16: an UNCHANGED field keeps
  /// the exact stored ml (its text is a rounded display
  /// conversion).
  (int?, bool) _parseGoal() {
    final text = _goal.text.trim();
    if (text.isEmpty) return (null, true);
    if (text == _goalLoadedText && _goalLoadedMl != null) {
      return (_goalLoadedMl, true);
    }
    final n = num.tryParse(text.replaceAll(',', '.'));
    final ml = n == null ? null : fromInputUnit(n, _store.displayUnit);
    if (ml == null || ml <= 0 || ml > kMaxGoalMl) {
      _goalError = WaterStrings.goalInvalid;
      return (null, false);
    }
    _goalError = null;
    return (ml, true);
  }

  /// Commits a parsed goal (or a clear, with null) and re-arms
  /// reminders against the new state: setting a goal turns
  /// tracking on immediately, clearing it disarms (founder
  /// amendment, Dec 6, 2026 — the goal is the switch; a clear
  /// never deletes logged water).
  Future<void> _commitGoal(int? ml) async {
    _goalLoadedText = ml == null ? '' : _goal.text.trim();
    _goalLoadedMl = ml;
    await _store.setGoal(ml);
    await _rearmVisibly();
  }

  /// The goal editor (Mock B: the goal card's select row opens
  /// it). The shipped field, its M16 semantics, and its live
  /// conversion hint move in with their keys; an emptied field
  /// saved clears the goal, exactly as the inline field did —
  /// and under the goal-is-the-switch rule, clearing is also
  /// how tracking turns off.
  Future<void> _editGoal() async {
    _syncGoalField();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var error = _goalError;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final unit = _store.displayUnit;
            return AlertDialog(
              backgroundColor: NotelColors.surface,
              title: Text(
                WaterStrings.goalHeading,
                style: TextStyle(color: NotelColors.textPrimary),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    key: const ValueKey('water-goal-field'),
                    controller: _goal,
                    autofocus: true,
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
                      errorText: error,
                    ),
                    onSubmitted: (_) async {
                      final (ml, ok) = _parseGoal();
                      if (!ok) {
                        setDialogState(() => error = _goalError);
                        return;
                      }
                      await _commitGoal(ml);
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    },
                  ),
                  // Live conversion hint, same as the shipped
                  // inline field (founder rider, Dec 5, 2026).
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
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text(WaterStrings.cancel),
                ),
                TextButton(
                  key: const ValueKey('water-goal-save'),
                  onPressed: () async {
                    final (ml, ok) = _parseGoal();
                    if (!ok) {
                      setDialogState(() => error = _goalError);
                      return;
                    }
                    await _commitGoal(ml);
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop();
                    }
                  },
                  child: const Text(WaterStrings.goalSave),
                ),
              ],
            );
          },
        );
      },
    );
    if (mounted) setState(() => _goalError = null);
  }

  /// Registers an add made on this screen for the Add card's
  /// in-card Undo row (Mock B), replacing the snackbar the
  /// shipped screen used for adds (the snackbar remains the
  /// delete path's Undo, via the edit dialog).
  void _registerAdd(WaterEntry entry, String detail) {
    if (!mounted) return;
    setState(() {
      _lastAddedId = entry.id;
      _lastAddedDetail = detail;
    });
  }

  Future<void> _undoLastAdded() async {
    final id = _lastAddedId;
    if (id == null) return;
    setState(() {
      _lastAddedId = null;
      _lastAddedDetail = null;
    });
    await _store.deleteEntry(id);
  }

  Future<void> _addServing(String label, int ml) async {
    final entry = await _store.addEntry(
      amountMl: ml,
      drinkType: DrinkType.water,
      amountSource: AmountSource.serving,
      route: RouteSource.waterScreen,
    );
    _registerAdd(entry, '$label · ${formatServing(ml, _store.displayUnit)}');
  }

  /// The mock's inline custom row: the typed amount, stored
  /// exactly (D8), as a stated Water drink. Other drink types
  /// stay reachable through every entry's edit dialog.
  Future<void> _addCustomInline() async {
    final unit = _store.displayUnit;
    final n = num.tryParse(_customAmount.text.trim().replaceAll(',', '.'));
    final ml = n == null ? null : fromInputUnit(n, unit);
    if (ml == null || ml <= 0 || ml > kMaxDrinkMl) {
      _showError(WaterStrings.amountInvalid);
      return;
    }
    final entry = await _store.addEntry(
      amountMl: ml,
      drinkType: DrinkType.water,
      amountSource: AmountSource.stated,
      route: RouteSource.waterScreen,
    );
    _registerAdd(entry, formatServing(ml, unit));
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
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(),
            Expanded(
              child: ListenableBuilder(
                listenable: _store,
                builder: (context, _) {
                  _syncCustomField();
                  final on = _store.featureEnabled;
                  return ListView(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                    children: on
                        ? [
                            _summaryCard(),
                            _addCard(),
                            _todayCard(),
                            _goalCard(),
                            _historyCard(),
                            _settingsCard(),
                          ]
                        : [
                            // Founder amendment (Dec 6, 2026): no
                            // goal → tracking is off, and the goal
                            // card is the way in. Setting a goal
                            // turns the full screen on immediately;
                            // there is no toggle anywhere.
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                WaterStrings.trackingOff,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: NotelColors.textSecondary,
                                ),
                              ),
                            ),
                            _goalCard(),
                          ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The mock's header: round glass back button, centered title,
  /// round glass gear that scrolls to the settings section.
  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 5),
      child: Row(
        children: [
          _roundGlassButton(
            icon: Icons.chevron_left,
            size: 22,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Text(
              WaterStrings.screenTitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
          _roundGlassButton(
            icon: Icons.settings,
            size: 20,
            onTap: () => unawaited(_scrollTo(_settingsKey)),
          ),
        ],
      ),
    );
  }

  Widget _roundGlassButton({
    required IconData icon,
    required double size,
    required VoidCallback onTap,
  }) {
    return Container(
      width: 40,
      height: 40,
      decoration: NotelGlass.circleDecoration(
        lightFallback: BoxDecoration(
          shape: BoxShape.circle,
          color: NotelColors.surface,
          border: Border.all(color: NotelColors.cardBorder),
        ),
      ),
      child: CustomPaint(
        foregroundPainter: NotelGlass.rimPainter(20),
        child: Material(
          type: MaterialType.transparency,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Icon(icon, size: size, color: NotelColors.textPrimary),
          ),
        ),
      ),
    );
  }

  /// Keeps the custom-amount field on the Glass serving (its
  /// mock default) until the user types in it; a unit or serving
  /// change re-seeds an untouched field.
  void _syncCustomField() {
    if (_customTouched) return;
    final seed =
        '${toInputUnit(_store.servings.glassMl, _store.displayUnit)}';
    if (_customAmount.text != seed) _customAmount.text = seed;
  }

  // ── Summary card ────────────────────────────────────────────────

  Widget _summaryCard() {
    final day = _store.today;
    final unit = _store.displayUnit;
    final goal = day.goalMl;
    final pct = day.percentOfGoal;
    return _card(
      key: const ValueKey('water-bottle-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            icon: _glowIcon(Icons.water_drop, NotelColors.info),
            text: WaterStrings.screenTitle,
            end: goal == null
                ? null
                : day.goalHit
                ? Text(
                    WaterStrings.goalReached,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.success,
                    ),
                  )
                : Text(
                    '$pct%',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF7CC4FF),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              WaterBottle(
                day: day,
                unit: unit,
                bottleWidth: 37,
                bottleHeight: 68,
                bare: true,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      formatVolume(day.totalMl, unit),
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      WaterStrings.screenProgress(day, unit),
                      key: const ValueKey('water-progress-text'),
                      style: TextStyle(
                        fontSize: 14,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (goal != null) ...[
            const SizedBox(height: 4),
            _goalTrack(day.fillFraction),
          ],
        ],
      ),
    );
  }

  /// The Today Summary finish-line track, recast for water
  /// (Mock B): inset line, blue gradient fill, the start diamond
  /// in a dark disc, and the finish badge as a glowing droplet
  /// disc at the goal. Fill changes animate 220ms easeInOut (the
  /// Home track's motion); reduced motion renders instantly.
  Widget _goalTrack(double fraction) {
    final reduced = animationsDisabled(context);
    return SizedBox(
      height: 30,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: fraction.clamp(0.0, 1.0)),
        duration: reduced
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeInOut,
        builder: (context, t, _) => LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final fillWidth = (width - 24) * t;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 12,
                  right: 12,
                  top: 13,
                  child: Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: NotelGlass.isActive
                          ? const Color(0xFF34323C)
                          : NotelColors.divider,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  top: 13,
                  child: Container(
                    width: fillWidth,
                    height: 4,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF2F7FE0), Color(0xFF5DB3FF)],
                      ),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 3,
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: NotelGlass.isActive
                          ? const Color(0xFF0C0B10)
                          : NotelColors.surfaceHigh,
                    ),
                    child: Center(
                      child: Transform.rotate(
                        angle: 0.7853981633974483,
                        child: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: NotelColors.textPrimary,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFF6EC2FF), Color(0xFF2F7FE0)],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(
                            0xFF44AAFF,
                          ).withValues(alpha: 0.5),
                          blurRadius: 14,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.water_drop,
                      size: 15,
                      color: Color(0xFF0D2138),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ── Add card ────────────────────────────────────────────────────

  Widget _addCard() {
    final s = _store.servings;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(
            icon: _glowIcon(Icons.add_circle, NotelColors.primaryText),
            text: WaterStrings.addHeading,
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              _servingTile(WaterStrings.sip, s.sipMl),
              const SizedBox(width: 9),
              _servingTile(WaterStrings.glass, s.glassMl),
              const SizedBox(width: 9),
              _servingTile(WaterStrings.bottle, s.bottleMl),
            ],
          ),
          const SizedBox(height: 9),
          _customRow(),
          if (_lastAddedId != null) _undoRow(),
        ],
      ),
    );
  }

  Widget _servingTile(String label, int ml) {
    final unit = _store.displayUnit;
    return Expanded(
      child: Container(
        decoration: NotelGlass.decoration(
          radius: 14,
          lightFallback: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: NotelColors.cardBorder),
          ),
        ),
        child: CustomPaint(
          foregroundPainter: NotelGlass.rimPainter(14),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => unawaited(_addServing(label, ml)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Column(
                  children: [
                    Icon(
                      Icons.water_drop,
                      size: 19,
                      color: NotelColors.info,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      formatServing(ml, unit),
                      style: TextStyle(
                        fontSize: 12,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The mock's custom row: an inline amount field in the inset
  /// row, the live display-only conversion hint (the Dec 5,
  /// 2026 rider), and the gradient Add button (the Home finish
  /// badge gradient, dark ink).
  Widget _customRow() {
    final unit = _store.displayUnit;
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 13, right: 6),
      decoration: _insetDecoration,
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: TextField(
              key: const ValueKey('water-custom-field'),
              controller: _customAmount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary,
              ),
              decoration: const InputDecoration(
                border: InputBorder.none,
                isCollapsed: true,
              ),
              onChanged: (_) => _customTouched = true,
              onSubmitted: (_) => unawaited(_addCustomInline()),
            ),
          ),
          Text(
            inputUnitLabel(unit),
            style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
          ),
          Expanded(
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _customAmount,
              builder: (context, _, _) {
                final n = num.tryParse(
                  _customAmount.text.trim().replaceAll(',', '.'),
                );
                final hint = (n == null || n <= 0)
                    ? null
                    : waterConversionHint(fromInputUnit(n, unit), unit);
                if (hint == null) return const SizedBox.shrink();
                return Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    hint,
                    key: const ValueKey('water-custom-conversion'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 9),
          Container(
            height: 34,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF9A87FF), Color(0xFF6D57EE)],
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('water-custom-add'),
                onTap: () => unawaited(_addCustomInline()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 15),
                  child: Center(
                    child: Text(
                      WaterStrings.add,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF14102A),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The mock's post-add row: "Drink added · Glass · 250 ml"
  /// with the Undo action at the end.
  Widget _undoRow() {
    final style = TextStyle(
      fontSize: 12.5,
      color: NotelColors.textSecondary,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 7),
      child: Row(
        children: [
          Text(WaterStrings.drinkAdded, style: style),
          Flexible(
            child: Text(
              ' · $_lastAddedDetail',
              style: style,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_undoLastAdded()),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              WaterStrings.undo,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: NotelColors.primaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Today card ──────────────────────────────────────────────────

  /// The mock's entry name: "Water · Glass" — the drink type
  /// plus the serving word when the amount is a configured
  /// serving; other drinks carry their type name alone.
  String _entryName(WaterEntry e) {
    final type = WaterStrings.drinkType(e.drinkType);
    if (e.drinkType != DrinkType.water) return type;
    final s = _store.servings;
    final word = e.amountMl == s.sipMl
        ? WaterStrings.sip
        : e.amountMl == s.glassMl
        ? WaterStrings.glass
        : e.amountMl == s.bottleMl
        ? WaterStrings.bottle
        : null;
    return word == null ? type : '$type · $word';
  }

  Widget _todayCard() {
    final entries = _store.entriesForDay(_store.todayKey).reversed.toList();
    final unit = _store.displayUnit;
    final loc = MaterialLocalizations.of(context);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(
            icon: _glowIcon(
              Icons.calendar_month,
              NotelColors.primaryText,
            ),
            text: WaterStrings.todayHeading,
            end: entries.isEmpty
                ? null
                : Text(
                    '${entries.length} '
                    'drink${entries.length == 1 ? '' : 's'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.textSecondary,
                    ),
                  ),
          ),
          const SizedBox(height: 2),
          if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                WaterStrings.emptyToday,
                style: TextStyle(
                  fontSize: 14,
                  color: NotelColors.textSecondary,
                ),
              ),
            ),
          for (var i = 0; i < entries.length; i++)
            Container(
              decoration: i == 0
                  ? null
                  : BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: NotelGlass.isActive
                              ? NotelColors.legacyDarkHairlineFaint
                              : NotelColors.divider,
                        ),
                      ),
                    ),
              child: InkWell(
                key: ValueKey('water-entry-${entries[i].id}'),
                onTap: () => unawaited(_editEntry(entries[i])),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 58,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            loc.formatTimeOfDay(
                              TimeOfDay.fromDateTime(
                                DateTime.fromMillisecondsSinceEpoch(
                                  entries[i].timestampMs,
                                ),
                              ),
                            ),
                            style: TextStyle(
                              fontSize: 12.5,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _entryName(entries[i]),
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                height: 18 / 14.5,
                                color: NotelColors.textPrimary,
                              ),
                            ),
                            if (entries[i].drinkType ==
                                DrinkType.ivFluids)
                              Text(
                                WaterStrings.ivRow,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 16 / 12,
                                  color: NotelColors.textSecondary,
                                ),
                              )
                            else if (entries[i].isAssumed)
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: Wrap(
                                  crossAxisAlignment:
                                      WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      'From a log entry · ',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: NotelColors.textSecondary,
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: const Color(
                                            0xFF7CC4FF,
                                          ).withValues(alpha: 0.35),
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        WaterStrings.assumedChip,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: NotelGlass.isActive
                                              ? const Color(0xFFA8D4FF)
                                              : NotelColors.info,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      ' · ',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: NotelColors.textSecondary,
                                      ),
                                    ),
                                    GestureDetector(
                                      onTap: () => unawaited(
                                        _editEntry(entries[i]),
                                      ),
                                      child: Text(
                                        WaterStrings.assumedEdit,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: NotelColors.primaryText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        formatVolume(entries[i].amountMl, unit),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Goal card ───────────────────────────────────────────────────

  /// The mock's bars glyph (Weekly Snapshot's title icon shape,
  /// in the accent tint the mock gives it).
  Widget _barsIcon() {
    Widget bar(double h) => Container(
      width: 4,
      height: h,
      decoration: BoxDecoration(
        color: NotelColors.primaryText,
        borderRadius: BorderRadius.circular(1),
      ),
    );
    return SizedBox(
      width: 20,
      height: 20,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          bar(11),
          const SizedBox(width: 2),
          bar(16),
          const SizedBox(width: 2),
          bar(7),
        ],
      ),
    );
  }

  Widget _goalCard() {
    final unit = _store.displayUnit;
    final goal = _store.todayGoal;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            icon: _barsIcon(),
            text: WaterStrings.goalHeading,
            // The history shortcut exists only in the on state —
            // the off state (no goal) has no history card below.
            end: _store.featureEnabled
                ? IconButton(
                    onPressed: () => unawaited(_scrollTo(_historyKey)),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    icon: Icon(
                      Icons.history,
                      size: 19,
                      color: NotelColors.textSecondary,
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 9),
          InkWell(
            key: const ValueKey('water-goal-select'),
            onTap: () => unawaited(_editGoal()),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: _insetDecoration,
              child: Row(
                children: [
                  Text(
                    goal == null
                        ? WaterStrings.goalHint
                        : formatVolume(goal, unit),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.primaryText,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 18,
                    color: NotelColors.primary,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            WaterStrings.goalHelper,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              color: NotelColors.textSecondary,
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
      key: _historyKey,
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
          key: _settingsKey,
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
      ],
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
