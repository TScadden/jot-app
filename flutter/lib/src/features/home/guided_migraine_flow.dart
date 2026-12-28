import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/migraine_controller.dart';
import '../../data/migraine_time_format.dart';
import '../../theme/animations.dart';
import '../../theme/notel_colors.dart';
import 'migraine_block.dart';

Future<void> openGuidedMigraineFlow(BuildContext context, {
  required MigraineController controller,
  ValueChanged<String>? onOpenLoggedEntry,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: NotelColors.background,
  builder: (context) => FractionallySizedBox(
    heightFactor: .92,
    child: ListView(
      padding: EdgeInsets.fromLTRB(22, 24, 22, 24 + MediaQuery.viewInsetsOf(context).bottom),
      children: [GuidedMigraineFlow(controller: controller, onOpenLoggedEntry: onOpenLoggedEntry)],
    ),
  ),
);

/// A recording UI only: choices record what the user took, never advice.
class GuidedMigraineFlow extends StatefulWidget {
  const GuidedMigraineFlow({super.key, required this.controller,
      this.onOpenLoggedEntry});

  final MigraineController controller;
  final ValueChanged<String>? onOpenLoggedEntry;

  @override
  State<GuidedMigraineFlow> createState() => _GuidedMigraineFlowState();
}

class _GuidedMigraineFlowState extends State<GuidedMigraineFlow> {
  static const _choices = ['Acetaminophen', 'Ibuprofen', 'Naproxen'];
  final _medications = <String>{};
  final _other = TextEditingController();
  Timer? _tick;
  final _secondsTick = ValueNotifier<int>(0);
  int _pain = 5;
  int _relief = 5;
  bool _reliefRated = false;
  bool _autoTimer = true;
  bool _none = false;
  bool _includeOther = false;
  bool _busy = false;
  int? _justFinishedId;
  String? _error;
  GuidedMigraineDraftScope? _draftScope;

  MigraineController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    _restoreDraft();
    _updateTick();
  }

  @override
  void didUpdateWidget(covariant GuidedMigraineFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == _controller) return;
    oldWidget.controller.removeListener(_changed);
    _controller.addListener(_changed);
    _restoreDraft(force: true);
    _updateTick();
  }

  void _changed() {
    if (!mounted) return;
    _restoreDraft();
    _updateTick();
    setState(() {});
  }

  void _restoreDraft({bool force = false}) {
    final scope = _controller.guidedFinishDraftScope;
    if (_draftScope == scope && !force) return;
    _draftScope = scope;
    _loadDraftFields(_controller.guidedFinishDraft);
  }

  void _loadDraftFields(GuidedMigraineFinishDraft? draft) {
    _reliefRated = draft?.reliefScore != null;
    _relief = draft?.reliefScore ?? 5;
    _none = draft?.none ?? false;
    _includeOther = draft?.includeOther ?? false;
    _medications
      ..clear()
      ..addAll(draft?.selectedMedications ?? const <String>{});
    _other.text = draft?.otherText ?? '';
  }

  void _changeDraft(VoidCallback update) {
    final scope = _draftScope;
    if (_busy || scope == null ||
        scope != _controller.guidedFinishDraftScope) {
      return;
    }
    setState(() {
      update();
      _controller.updateGuidedFinishDraft(scope, (
        reliefScore: _reliefRated ? _relief : null,
        selectedMedications: _medications,
        none: _none,
        includeOther: _includeOther,
        otherText: _other.text,
      ));
    });
  }

  void _discardDraft() {
    final scope = _draftScope;
    if (_busy || scope == null ||
        scope != _controller.guidedFinishDraftScope) {
      return;
    }
    setState(() {
      _controller.updateGuidedFinishDraft(scope, null);
      _loadDraftFields(null);
    });
  }

  void _updateTick() {
    final attack = _controller.activeAttack;
    if (attack != null && attack.isGuided &&
        attack.guidedEndTimestamp == null) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
          _secondsTick.value++;
        }
      });
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _tick?.cancel();
    _secondsTick.dispose();
    _other.dispose();
    super.dispose();
  }

  Future<void> _submit(Future<bool> Function() operation, String failure,
      {VoidCallback? onSuccess}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await operation();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        onSuccess?.call();
      } else {
        _error = failure;
      }
    });
  }

  Future<void> _start() => _submit(
        () => _controller.startGuidedAttack(pain: _pain, autoTimer: _autoTimer),
        'Could not start the attack. Try again.',
        onSuccess: () => _justFinishedId = null,
      );

  Future<void> _finish() => _submit(
        () => _controller.finishGuidedTimer(),
        'Could not end the timer. Try again.',
      );

  Future<void> _save() async {
    final scope = _draftScope;
    if (scope == null || scope != _controller.guidedFinishDraftScope) return;
    final other = _other.text.trim();
    if (_includeOther && other.isEmpty) return;
    final id = _controller.activeAttack?.id;
    final meds = <String>[
      for (final name in _choices) if (_medications.contains(name)) name,
      if (_includeOther) other,
    ];
    await _submit(
      () => _controller.completeGuidedAttack(
          reliefScore: _reliefRated ? _relief : null,
          medsTaken: _none || meds.isNotEmpty ? meds : null),
      'Could not save this attack. Your draft is still here.',
      onSuccess: () {
        _justFinishedId = id;
        _loadDraftFields(null);
      },
    );
  }

  Widget _scale({
    required String title, required int value, required ValueChanged<int> onChanged,
    required String low, required String high, required Key key,
    bool relief = false,
  }) {
    void changeValue(double v) {
      if (relief) {
        _changeDraft(() => onChanged(v.round()));
      } else {
        setState(() => onChanged(v.round()));
      }
    }
    final reduced = animationsDisabled(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 8),
      ExcludeSemantics(child: Center(child: TweenAnimationBuilder<double>(
        tween: Tween(end: (relief ? 10 - value : value) / 10),
        duration: reduced ? Duration.zero : const Duration(milliseconds: 140),
        builder: (_, amount, _) => CustomPaint(
            size: const Size(190, 154), painter: _MigraineShape(amount)),
      ))),
      Text(relief && !_reliefRated ? 'Choose your relief' : '$value/10',
          textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
      Semantics(label: title, child: Slider(
        key: key, value: value.toDouble(), min: 0, max: 10, divisions: 10,
        label: '$value', semanticFormatterCallback: (v) => '${v.round()} out of 10',
        onChanged: _busy ? null : changeValue,
        onChangeEnd: _busy ? null : changeValue,
      )),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text(low), Text(high)]),
    ]);
  }

  String _elapsed(int start, int? deadline) {
    final now = _controller.nowMs();
    final end = deadline == null ? now : math.min(now, deadline);
    final seconds = math.max(0, (end - start) ~/ 1000);
    String pad(int n) => '$n'.padLeft(2, '0');
    return '${pad(seconds ~/ 3600)}:${pad((seconds ~/ 60) % 60)}:${pad(seconds % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final attack = _controller.activeAttack;
    if (attack != null && !attack.isGuided) {
      return MigraineBlock(controller: _controller, onOpenLoggedEntry: widget.onOpenLoggedEntry);
    }
    final logged = _controller.lastLoggedAttack;
    final title = Theme.of(context).textTheme.titleLarge;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ExcludeSemantics(child: Center(child: Image.asset(
        'assets/images/ic_tabs_note.png', width: 32, height: 32, fit: BoxFit.contain,
      ))),
      const SizedBox(height: 16),
      if (attack == null && _justFinishedId != null) ...[
        Text(logged?.id == _justFinishedId ? 'Migraine logged' : 'Saved on this phone',
            style: title, textAlign: TextAlign.center),
        if (logged?.id == _justFinishedId && logged?.trendsEntryId != null &&
            widget.onOpenLoggedEntry != null)
          FilledButton(onPressed: () => widget.onOpenLoggedEntry!(logged!.trendsEntryId!),
              child: const Text('View in History'))
        else
          const Text('Waiting to sync.', textAlign: TextAlign.center),
        TextButton(onPressed: () => setState(() => _justFinishedId = null),
            child: const Text('Done')),
      ] else if (attack == null) ...[
        _scale(title: 'How are you feeling right now?', value: _pain,
            onChanged: (v) => _pain = v, low: 'No pain', high: 'Worst pain',
            key: const ValueKey('guided_migraine_pain')),
        const SizedBox(height: 16),
        SwitchListTile(contentPadding: EdgeInsets.zero,
          title: const Text('Auto-end after 90 minutes'),
          subtitle: Text(_autoTimer ? 'Stops automatically unless you end it sooner.'
                : 'Runs until you tap End attack.'),
          value: _autoTimer,
          onChanged: _busy ? null : (v) => setState(() => _autoTimer = v)),
        FilledButton(onPressed: _busy ? null : _start,
          child: const Text('Lock in & start')),
      ] else if (attack.guidedEndTimestamp == null) ...[
        Text('Migraine in progress', style: title),
        Text('Starting pain: ${attack.guidedInitialPain}/10'),
        const SizedBox(height: 20),
        Semantics(label: 'Elapsed time', child: ListenableBuilder(
          listenable: _secondsTick,
          builder: (context, _) => Text(
            _elapsed(attack.startTimestamp, attack.guidedAutoEndAtMs),
            style: Theme.of(context).textTheme.displaySmall,
            textAlign: TextAlign.center,
          ),
        )),
        Text(attack.guidedAutoEndAtMs == null ? 'Ends when you tap End attack.' :
            'Auto-ends at 90 minutes.'),
        if (attack.guidedAutoTimer && !_controller.notificationPosted)
          const Text('Notifications are off. You can end the attack here.'),
        const SizedBox(height: 24),
        FilledButton(onPressed: _busy ? null : _finish,
          child: const Text('End attack')),
      ] else ...[
        _scale(title: 'How much relief do you feel now?', value: _relief,
            onChanged: (v) { _relief = v; _reliefRated = true; },
            low: 'No relief', high: 'Fully relieved', relief: true,
            key: const ValueKey('guided_migraine_relief')),
        if (_reliefRated)
          TextButton(onPressed: _busy ? null : () => _changeDraft(() => _reliefRated = false),
              child: const Text('Clear relief rating')),
        const SizedBox(height: 12),
        Text('What did you take?', style: title),
        const Text('Select what you already took, if anything.'),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final name in _choices)
            FilterChip(label: Text(name), selected: _medications.contains(name),
              onSelected: _busy ? null : (v) => _changeDraft(() {
                _none = false;
                if (v) { _medications.add(name); } else { _medications.remove(name); }
              })),
          FilterChip(label: const Text('None'), selected: _none,
            onSelected: _busy ? null : (v) => _changeDraft(() {
              _none = v;
              if (v) { _medications.clear(); _includeOther = false; _other.clear(); }
            })),
          FilterChip(label: const Text('Other…'), selected: _includeOther,
              onSelected: _busy ? null : (v) => _changeDraft(() {
                _none = false; _includeOther = v;
              })),
        ]),
        if (_includeOther)
          TextField(controller: _other, enabled: !_busy, maxLength: 80,
            decoration: const InputDecoration(labelText: 'What did you take?'),
            onChanged: (_) => _changeDraft(() {})),
        const SizedBox(height: 16),
        Text('Duration: ${formatElapsedDuration(attack.elapsedMinutes(_controller.nowMs()))}'),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy || (_includeOther && _other.text.trim().isEmpty) ? null : _save,
          child: const Text('Finish & log')),
        if (_controller.guidedFinishDraft != null)
          TextButton(onPressed: _busy ? null : _discardDraft,
              child: const Text('Clear draft')),
      ],
      if (_busy)
        Semantics(liveRegion: true, label: 'Updating attack',
            child: const LinearProgressIndicator()),
      if (_error != null)
        Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: NotelColors.error))),
    ]);
  }
}

class _MigraineShape extends CustomPainter {
  const _MigraineShape(this.intensity);
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final base = Color.lerp(const Color(0xff977af6), const Color(0xffd286bd), intensity)!;
    final glow = Paint()..shader = RadialGradient(colors: [
      base.withValues(alpha: .16), base.withValues(alpha: 0),
    ]).createShader(Rect.fromCircle(center: center, radius: size.shortestSide / 2));
    canvas.drawCircle(center, size.shortestSide / 2, glow);
    for (var layer = 0; layer < 5; layer++) {
      final path = Path();
      for (var n = 0; n <= 160; n++) {
        final a = n * math.pi * 2 / 160;
        final wave = (math.cos(a * 7 + layer * .38) + 1) / 2;
        final amp = .055 + intensity * .20;
        final radius = (65 - layer * 9) *
            (1 - amp + 2 * amp * math.pow(wave, 1 + 4 * intensity).toDouble());
        final dx = center.dx + math.cos(a) * radius;
        final dy = center.dy + math.sin(a) * radius;
        if (n == 0) { path.moveTo(dx, dy); } else { path.lineTo(dx, dy); }
      }
      path.close();
      canvas.drawPath(path, Paint()..color = base.withValues(alpha: .09 + layer * .027));
      canvas.drawPath(path, Paint()..color = base.withValues(alpha: .42 + layer * .09)
        ..style = PaintingStyle.stroke..strokeWidth = 1.4);
    }
  }

  @override
  bool shouldRepaint(covariant _MigraineShape oldDelegate) => oldDelegate.intensity != intensity;
}
