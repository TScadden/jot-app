import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Dec 2026 — the speak screen behind the Quick Log mic.
///
/// Full-bleed and dark: a sparkle that breathes with the user's voice, a
/// running timer, and the live transcript in a card at the bottom. The
/// recognizer runs headless (no system dialog over this), so everything
/// the user sees while speaking is Tabs.
///
/// Three phases, one screen:
///  * [VoiceSpeakPhase.listening] — the mic is open, the transcript grows.
///  * [VoiceSpeakPhase.paused] — the mic is shut, the words are kept.
///  * [VoiceSpeakPhase.sorted] — the server has turned the transcript into
///    a log entry, shown for the user to confirm or edit.
///
/// Pops a [VoiceSpeakOutcome] when the user is done with it, or null if
/// they back out with nothing said. Nothing is saved here: the caller
/// owns the save, so the speak screen can never write an entry the user
/// did not confirm.
enum VoiceSpeakPhase { listening, paused, sorting, sorted }

/// What the speak screen hands back, and what the user meant by it.
///
/// [confirmed] is the difference between "Add to log", which is the
/// user saying save this, and "Edit" or the keyboard button, which is
/// them asking to go on working on the words by hand. Quick Log saves
/// only the first (Dec 24, 2026 — Tyson: Add to log should log it).
@immutable
class VoiceSpeakOutcome {
  const VoiceSpeakOutcome({required this.parse, required this.confirmed});

  final VoiceLogParse parse;
  final bool confirmed;
}

class VoiceSpeakScreen extends StatefulWidget {
  const VoiceSpeakScreen({
    super.key,
    required this.categories,
    this.backend,
    this.session,
  });

  /// Category id → name, exactly what the server's parser chooses from.
  /// It never answers with an id that is not in here.
  final Map<String, String> categories;

  /// Injected in tests. The screen makes its own otherwise.
  final TabsBackend? backend;
  final VoiceSession? session;

  @override
  State<VoiceSpeakScreen> createState() => _VoiceSpeakScreenState();
}

class _VoiceSpeakScreenState extends State<VoiceSpeakScreen>
    with SingleTickerProviderStateMixin {
  late final VoiceSession _session = widget.session ?? VoiceSession();
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  VoiceSpeakPhase _phase = VoiceSpeakPhase.listening;
  String _transcript = '';
  String? _error;
  VoiceLogParse? _parse;

  /// Seconds spoken. Counted here rather than from the recognizer, which
  /// restarts at every pause and would reset a timer of its own.
  int _seconds = 0;
  Timer? _ticker;

  /// Smoothed loudness, 0-1. The raw dB from Android is spiky; the
  /// sparkle would jitter on it.
  double _level = 0;

  @override
  void initState() {
    super.initState();
    _session
      ..onTranscript = (text) {
        if (!mounted) return;
        setState(() => _transcript = text);
      }
      ..onLevel = (db) {
        if (!mounted) return;
        // Android reports roughly -2..10 dB. Anything quieter is silence.
        final normalized = ((db + 2) / 12).clamp(0.0, 1.0);
        setState(() => _level = _level * 0.7 + normalized * 0.3);
      }
      ..onError = (error, text) {
        if (!mounted) return;
        setState(() {
          _transcript = text.isNotEmpty ? text : _transcript;
          _error = error.message;
          _phase = VoiceSpeakPhase.paused;
        });
        _stopTicker();
      };
    _begin();
  }

  @override
  void dispose() {
    _stopTicker();
    _pulse.dispose();
    // Fire and forget: the screen is going away either way, and leaving
    // the mic open would be worse than an unawaited future.
    unawaited(_session.cancel().then((_) => _session.dispose()));
    super.dispose();
  }

  Future<void> _begin() async {
    try {
      if (!await _session.isRecognitionAvailable()) {
        if (!mounted) return;
        setState(() {
          _error = 'This device has no speech recognizer. Type it instead.';
          _phase = VoiceSpeakPhase.paused;
        });
        return;
      }
      if (!await _session.hasPermission()) {
        final granted = await _session.requestPermission();
        if (!mounted) return;
        if (!granted) {
          setState(() {
            _error = 'Tabs needs microphone access to listen.';
            _phase = VoiceSpeakPhase.paused;
          });
          return;
        }
      }
      await _session.start();
      if (!mounted) return;
      setState(() {
        _error = null;
        _phase = VoiceSpeakPhase.listening;
      });
      _startTicker();
    } on VoiceInputException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _phase = VoiceSpeakPhase.paused;
      });
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _seconds++);
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  Future<void> _pause() async {
    _stopTicker();
    try {
      final text = await _session.stop();
      if (!mounted) return;
      setState(() {
        if (text.isNotEmpty) _transcript = text;
        _level = 0;
        _phase = VoiceSpeakPhase.paused;
      });
    } on VoiceInputException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _phase = VoiceSpeakPhase.paused;
      });
    }
  }

  Future<void> _resume() async {
    try {
      await _session.start();
      if (!mounted) return;
      setState(() {
        _error = null;
        _phase = VoiceSpeakPhase.listening;
      });
      _startTicker();
    } on VoiceInputException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  /// Sends the transcript to be sorted. A failed parse is not a dead end:
  /// the screen falls back to the words themselves with the fields blank,
  /// so the user never loses what they said to a server error.
  Future<void> _sort() async {
    final transcript = _transcript.trim();
    if (transcript.isEmpty) return;
    if (_session.isListening) await _pause();
    if (!mounted) return;
    setState(() => _phase = VoiceSpeakPhase.sorting);
    final backend = widget.backend ?? TabsBackend();
    final parse =
        await backend.parseVoiceLog(transcript, widget.categories);
    if (!mounted) return;
    setState(() {
      _parse = parse ?? VoiceLogParse(text: transcript);
      _error = parse == null
          ? "Couldn't sort that one — here are your words."
          : null;
      _phase = VoiceSpeakPhase.sorted;
    });
  }

  void _confirm() {
    final parse = _parse;
    if (parse == null) return;
    Navigator.of(context)
        .pop(VoiceSpeakOutcome(parse: parse, confirmed: true));
  }

  /// "Type it instead" and the × both leave with nothing saved — but the
  /// keyboard route hands the words over, so a long entry is not lost
  /// just because the recognizer heard it imperfectly.
  void _handOverToKeyboard() {
    final transcript = _transcript.trim();
    Navigator.of(context).pop(
      transcript.isEmpty
          ? null
          : VoiceSpeakOutcome(
              // Hand over what was sorted if there is any, so a tap on
              // Edit does not throw away the tidied text.
              parse: _parse ?? VoiceLogParse(text: transcript),
              confirmed: false,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sorted = _phase == VoiceSpeakPhase.sorted;
    return Scaffold(
      backgroundColor: NotelColors.defaultBackground,
      body: Stack(
        children: [
          const _AmbientWash(),
          SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 12,
                  left: 16,
                  child: _GhostButton(
                    icon: Icons.close,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
                if (!sorted)
                  Positioned(
                    top: 12,
                    right: 16,
                    child: _GhostButton(
                      icon: Icons.keyboard_alt_outlined,
                      tooltip: 'Type it instead',
                      onPressed: _handOverToKeyboard,
                    ),
                  ),
                if (sorted) _buildSorted() else _buildSpeaking(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Listening / paused ────────────────────────────────────────────

  Widget _buildSpeaking() {
    final listening = _phase == VoiceSpeakPhase.listening;
    final sorting = _phase == VoiceSpeakPhase.sorting;
    final hasWords = _transcript.trim().isNotEmpty;
    return Column(
      children: [
        const Spacer(flex: 3),
        AnimatedBuilder(
          animation: _pulse,
          builder: (context, _) => CustomPaint(
            size: const Size(220, 220),
            painter: SparklePainter(
              phase: _pulse.value,
              level: listening ? _level : 0,
              dimmed: !listening,
            ),
          ),
        ),
        const Spacer(flex: 2),
        _buildTimer(),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            _error ??
                (listening
                    ? 'Listening, speak naturally'
                    : sorting
                        ? 'Sorting what you said…'
                        : hasWords
                            ? 'Paused — resume, or sort what you said'
                            : 'Paused'),
            key: const Key('voiceSpeakCaption'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              color: _error != null
                  ? NotelColors.error
                  : NotelColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 26),
        _buildControls(listening: listening, sorting: sorting, hasWords: hasWords),
        const Spacer(flex: 2),
        if (hasWords) _TranscriptCard(text: _transcript, live: listening),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildTimer() {
    // Text.rich, never RichText: RichText starts from no style at all, so
    // the app font never reaches it (the digits render as blocks in the
    // capture harness, which is the visible tell).
    return Text.rich(
      key: const Key('voiceSpeakTimer'),
      TextSpan(
        children: [
          TextSpan(
            text: _seconds.toString().padLeft(2, '0'),
            style: TextStyle(
              fontSize: 60,
              fontWeight: FontWeight.w300,
              letterSpacing: -2,
              color: NotelColors.textPrimary,
              shadows: const [
                Shadow(color: Color(0x997C6EFF), blurRadius: 28),
              ],
            ),
          ),
          TextSpan(
            text: ' sec',
            style: TextStyle(
              fontSize: 60,
              fontWeight: FontWeight.w300,
              letterSpacing: -2,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControls({
    required bool listening,
    required bool sorting,
    required bool hasWords,
  }) {
    if (sorting) {
      return SizedBox(
        height: 46,
        width: 46,
        child: CircularProgressIndicator(
          strokeWidth: 2.5,
          color: NotelColors.primary,
        ),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _Pill(
          key: const Key('voiceSpeakPauseResume'),
          icon: listening ? Icons.pause : Icons.play_arrow,
          label: listening ? 'Pause' : 'Resume',
          onPressed: listening ? _pause : _resume,
        ),
        if (hasWords) ...[
          const SizedBox(width: 12),
          _Pill(
            key: const Key('voiceSpeakDone'),
            icon: Icons.auto_awesome,
            label: 'Done',
            filled: true,
            onPressed: _sort,
          ),
        ],
      ],
    );
  }

  // ── Sorted ────────────────────────────────────────────────────────

  Widget _buildSorted() {
    final parse = _parse!;
    final categoryName =
        parse.categoryId == null ? null : widget.categories[parse.categoryId];
    return Column(
      children: [
        const SizedBox(height: 18),
        Expanded(
          flex: 2,
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) => CustomPaint(
              size: const Size(130, 130),
              painter: SparklePainter(phase: _pulse.value, level: 0),
            ),
          ),
        ),
        Expanded(
          flex: 5,
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
              border: Border(top: BorderSide(color: NotelColors.cardBorder)),
            ),
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 22),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$_seconds ${_seconds == 1 ? 'second' : 'seconds'} '
                    '· Bandit sorted it',
                    style: TextStyle(
                      fontSize: 13,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _error ?? "Here's what I heard",
                    key: const Key('voiceSortedHeading'),
                    style: TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.4,
                      color: _error != null
                          ? NotelColors.error
                          : NotelColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.only(left: 14),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: NotelColors.primary.withValues(alpha: 0.6),
                          width: 2,
                        ),
                      ),
                    ),
                    child: Text(
                      parse.text,
                      key: const Key('voiceSortedText'),
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.45,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (categoryName != null)
                    _SortedField(label: 'Category', value: categoryName, dot: true),
                  if (parse.symptom != null)
                    _SortedField(
                      label: 'Symptom',
                      value: parse.severity == null
                          ? parse.symptom!
                          : '${parse.symptom} · severity ${parse.severity}',
                    ),
                  if (parse.alsoNoted.isNotEmpty)
                    _SortedField(
                      label: 'Also noted',
                      value: parse.alsoNoted.join(', '),
                    ),
                  if (parse.isBare)
                    Text(
                      'Nothing else to pull out — it goes in as a note.',
                      style: TextStyle(
                        fontSize: 14,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: _SheetButton(
                          key: const Key('voiceSortedEdit'),
                          label: 'Edit',
                          onPressed: _handOverToKeyboard,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: _SheetButton(
                          key: const Key('voiceSortedConfirm'),
                          label: 'Add to log',
                          primary: true,
                          onPressed: _confirm,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Pieces ───────────────────────────────────────────────────────────

/// The purple glow behind everything — two soft radials, top and bottom,
/// the reference's trick for keeping a black screen from reading flat.
class _AmbientWash extends StatelessWidget {
  const _AmbientWash();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.45),
                  radius: 0.9,
                  colors: [
                    NotelColors.primary.withValues(alpha: 0.18),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, 1.1),
                  radius: 1.0,
                  colors: [
                    NotelColors.primary.withValues(alpha: 0.2),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The four-point sparkle: a bright star, a larger ghost star turned 45°
/// behind it, and a dust field. [level] is the user's voice, 0-1 — it
/// swells the star, so the screen answers while they speak.
@visibleForTesting
class SparklePainter extends CustomPainter {
  SparklePainter({required this.phase, required this.level, this.dimmed = false});

  final double phase;
  final double level;
  final bool dimmed;

  static const int _dustCount = 56;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final breathe = 1 + 0.035 * math.sin(phase * 2 * math.pi);
    final radius = size.width / 2 * breathe * (1 + level * 0.12);
    final opacity = dimmed ? 0.45 : 1.0;

    canvas.drawCircle(
      center,
      radius * 1.05,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFF7C6EFF).withValues(alpha: 0.30 * opacity),
            Colors.transparent,
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 1.05)),
    );

    _dust(canvas, center, radius, opacity);

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(math.pi / 4);
    canvas.drawPath(
      _star(radius * 0.92),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFB9AEFF), Color(0xFF6E5CF5)],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: radius))
        ..color = Colors.white.withValues(alpha: 0.32 * opacity),
    );
    canvas.restore();

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.drawPath(
      _star(radius * 0.84),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: opacity),
            const Color(0xFFC9C1FF).withValues(alpha: opacity),
          ],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: radius)),
    );
    canvas.restore();
  }

  /// A four-point star drawn as cubics so the blades curve in, the way
  /// the reference's does — straight lines read as a compass rose.
  Path _star(double r) {
    final waist = r * 0.30;
    return Path()
      ..moveTo(0, -r)
      ..cubicTo(waist * 0.2, -waist, waist, -waist * 0.2, r, 0)
      ..cubicTo(waist, waist * 0.2, waist * 0.2, waist, 0, r)
      ..cubicTo(-waist * 0.2, waist, -waist, waist * 0.2, -r, 0)
      ..cubicTo(-waist, -waist * 0.2, -waist * 0.2, -waist, 0, -r)
      ..close();
  }

  void _dust(Canvas canvas, Offset center, double radius, double opacity) {
    // A fixed seed: the dust must not reshuffle on every frame.
    final random = math.Random(7);
    final paint = Paint()..color = const Color(0xFFD9D3FF);
    for (var i = 0; i < _dustCount; i++) {
      final angle = random.nextDouble() * 2 * math.pi;
      final distance = radius * (0.55 + random.nextDouble() * 0.85);
      final twinkle =
          0.5 + 0.5 * math.sin((phase + random.nextDouble()) * 2 * math.pi);
      canvas.drawCircle(
        center + Offset(math.cos(angle) * distance, math.sin(angle) * distance * 0.8),
        random.nextDouble() < 0.18 ? 1.8 : 1.0,
        paint
          ..color = const Color(0xFFD9D3FF)
              .withValues(alpha: (0.18 + twinkle * 0.42) * opacity),
      );
    }
  }

  @override
  bool shouldRepaint(SparklePainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.level != level ||
      oldDelegate.dimmed != dimmed;
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 20, color: NotelColors.textPrimary),
      style: IconButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: 0.07),
        shape: CircleBorder(
          side: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
        padding: const EdgeInsets.all(11),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
      ),
      style: TextButton.styleFrom(
        backgroundColor:
            filled ? NotelColors.primary : Colors.white.withValues(alpha: 0.08),
        foregroundColor: filled ? Colors.white : NotelColors.textPrimary,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: filled
              ? BorderSide.none
              : BorderSide(color: Colors.white.withValues(alpha: 0.10)),
        ),
      ),
    );
  }
}

/// The live transcript, in the reference's big glowing card. Capped at a
/// few lines and scrolled to the end — a long entry keeps the newest
/// words in view, which is the part the user is checking.
class _TranscriptCard extends StatefulWidget {
  const _TranscriptCard({required this.text, required this.live});

  final String text;
  final bool live;

  @override
  State<_TranscriptCard> createState() => _TranscriptCardState();
}

class _TranscriptCardState extends State<_TranscriptCard> {
  final ScrollController _scroll = ScrollController();

  @override
  void didUpdateWidget(_TranscriptCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('voiceTranscriptCard'),
      margin: const EdgeInsets.symmetric(horizontal: 18),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(36),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: widget.live
              ? const [Color(0xFF7C6EFF), Color(0xFF5A45D8), Color(0xFF2E2470)]
              : const [Color(0xFF3A3550), Color(0xFF2A2740)],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.live ? "You're saying" : 'You said',
            style: TextStyle(
              fontSize: 13,
              color: Colors.white.withValues(alpha: 0.66),
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              controller: _scroll,
              child: Text(
                widget.text,
                style: const TextStyle(
                  fontSize: 24,
                  height: 1.3,
                  letterSpacing: -0.3,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SortedField extends StatelessWidget {
  const _SortedField({required this.label, required this.value, this.dot = false});

  final String label;
  final String value;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: NotelColors.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.primary.withValues(alpha: 0.16)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
            ),
          ),
          if (dot) ...[
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: NotelColors.primary,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetButton extends StatelessWidget {
  const _SheetButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        backgroundColor:
            primary ? NotelColors.primary : Colors.white.withValues(alpha: 0.07),
        foregroundColor: primary ? Colors.white : NotelColors.textPrimary,
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: primary
              ? BorderSide.none
              : BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    );
  }
}
