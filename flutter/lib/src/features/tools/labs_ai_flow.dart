// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_ai_api.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_ai_scan.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_gate.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';

class LabsAiExit {
  final LabImportReceipt? receipt;
  final bool ordinaryCoachEligibility;

  const LabsAiExit({this.receipt, this.ordinaryCoachEligibility = false});
}

enum _Phase {
  availability,
  consent,
  working,
  review,
  saving,
  closing,
  outcome,
}

class LabsAiScreen extends StatefulWidget {
  final String fileName;
  final LabsAiScan scan;
  final LabsApi api;
  final LabsAiEntry entry;
  final void Function(LabsAiExit result) onExit;

  const LabsAiScreen({
    super.key,
    required this.fileName,
    required this.scan,
    required this.api,
    required this.entry,
    required this.onExit,
  });

  @override
  State<LabsAiScreen> createState() => _LabsAiScreenState();
}

class _LabsAiScreenState extends State<LabsAiScreen> {
  _Phase _phase = _Phase.availability;
  String? _attemptId;
  bool _dispatched = false;
  bool _committing = false;
  bool _consentBlocked = false;
  List<Uint8List> _pages = [];
  List<LabsAiCandidate> _rows = [];
  List<LabsAiUnreadable> _unreadable = [];
  final _edits = <int, Map<LabsAiField, String>>{};
  final _verified = <int>{};
  final _excluded = <int>{};
  int? _editing;
  int? _showSource;
  Timer? _deadline;
  String _message = LabsAiCopy.unavailable;
  LabsAiExit _result = const LabsAiExit();

  bool get _working => mounted && _phase == _Phase.working;

  @override
  void initState() {
    super.initState();
    unawaited(_availability());
  }

  Future<void> _availability() async {
    final availability = await widget.api.aiIntakeAvailability();
    if (!mounted || _phase != _Phase.availability) return;
    if (!availability.available) {
      _finish(LabsAiCopy.unavailable);
    } else if (availability.consentRequired) {
      // One-time first-use acceptance (founder decision, Dec 5,
      // 2026): the single gate stands in for every per-attempt
      // consent this screen used to collect.
      setState(() => _phase = _Phase.consent);
    } else {
      unawaited(_render());
    }
  }

  /// Take + render the scan exactly once. The rendered pages are
  /// held across a consent bounce so acceptance can resume at
  /// dispatch without re-reading the file.
  Future<void> _render() async {
    if (_phase == _Phase.working) return;
    final pdf = widget.scan.take();
    if (pdf == null) {
      _finish(LabsAiCopy.beforeDispatchFailed);
      return;
    }
    setState(() => _phase = _Phase.working);
    try {
      final pages = await renderLabsAiPages(pdf, active: () => _working);
      if (!_working) {
        _clearPages(pages);
        return;
      }
      _pages = pages;
      await _dispatch();
    } catch (error) {
      if (!_working) return;
      _finish(LabsAiCopy.beforeDispatchFailed);
    }
  }

  Future<void> _dispatch() async {
    if (_pages.isEmpty) return;
    setState(() => _phase = _Phase.working);
    try {
      final id = await widget.api.reserveAiIntake(widget.entry);
      if (!_working) {
        await _disposeRemote(id);
        return;
      }
      _attemptId = id;
      _dispatched = true;
      final outcome = await widget.api.uploadAiIntake(
        id,
        widget.entry,
        _pages,
      );
      if (!_working) return;
      if (outcome.explanationId == 'S-01' &&
          outcome.attemptId == id &&
          outcome.rows.isNotEmpty) {
        setState(() {
          _rows = outcome.rows;
          _unreadable = outcome.unreadable;
          _phase = _Phase.review;
        });
        _deadline = Timer(const Duration(minutes: 5), () {
          unawaited(_cancel(timeout: true));
        });
        return;
      }
      await _disposeRemote(id);
      if (!_working) return;
      _attemptId = null;
      final explanation = switch (outcome.explanationId) {
        'S-02' => LabsAiCopy.imaging,
        'S-03' => LabsAiCopy.genetic,
        'S-04' => LabsAiCopy.other,
        'S-06' => LabsAiCopy.abstain,
        'S-31' => LabsAiCopy.noRows,
        'S-39' => LabsAiCopy.providerDecline,
        _ => LabsAiCopy.processingFailed,
      };
      _finish(
        explanation,
        unreadable: outcome.explanationId == 'S-31'
            ? outcome.unreadable
            : const [],
        result: LabsAiExit(
          ordinaryCoachEligibility:
              outcome.route == 'ordinary-coach-document' &&
              outcome.explanationId == 'S-04',
        ),
      );
    } catch (error) {
      if (!_working) return;
      final id = _takeAttempt();
      if (id != null) await _disposeRemote(id);
      if (!_working) return;
      final code = error is LabsApiException ? error.code : '';
      if (code == 'AI_CONSENT_REQUIRED') {
        // The receipt on record stopped being live mid-flow (for
        // example a withdrawal in another session). The rendered
        // pages stay held; acceptance resumes at dispatch.
        setState(() {
          _dispatched = false;
          _consentBlocked = true;
          _phase = _Phase.consent;
        });
        return;
      }
      _finish(switch (code) {
        'LABS_AI_DISABLED' => LabsAiCopy.unavailable,
        'LABS_AI_UPLOAD_INVALID' => LabsAiCopy.beforeDispatchFailed,
        _ =>
          _dispatched
              ? LabsAiCopy.processingFailed
              : LabsAiCopy.beforeDispatchFailed,
      });
    }
  }

  String? _takeAttempt() {
    final id = _attemptId;
    _attemptId = null;
    return id;
  }

  Future<bool> _disposeRemote(String id) async {
    try {
      await widget.api.cancelAiIntake(id);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _cancel({bool timeout = false}) async {
    if (_phase == _Phase.closing || _phase == _Phase.outcome || _committing) {
      return;
    }
    final id = _takeAttempt();
    final sent = _dispatched;
    setState(() {
      _clear();
      _phase = _Phase.closing;
    });
    final discarded = id == null || await _disposeRemote(id);
    if (!mounted) return;
    _finish(
      timeout || !discarded
          ? LabsAiCopy.processingFailed
          : sent
          ? LabsAiCopy.stopped
          : LabsAiCopy.undone,
    );
  }

  void _finish(
    String message, {
    LabsAiExit result = const LabsAiExit(),
    List<LabsAiUnreadable> unreadable = const [],
  }) {
    setState(() {
      _clear();
      _result = result;
      _unreadable = unreadable;
      _message = message;
      _phase = _Phase.outcome;
    });
  }

  void _clearPages(List<Uint8List> pages) {
    for (final page in pages) {
      page.fillRange(0, page.length, 0);
    }
  }

  void _clear() {
    _deadline?.cancel();
    widget.scan.dispose();
    _clearPages(_pages);
    _pages = [];
    _rows = [];
    _unreadable = [];
    _edits.clear();
    _verified.clear();
    _excluded.clear();
    _editing = null;
    _showSource = null;
  }

  @override
  void dispose() {
    final id = _takeAttempt();
    _clear();
    if (id != null && !_committing) unawaited(_disposeRemote(id));
    super.dispose();
  }

  Future<void> _save() async {
    if (_phase != _Phase.review || _verified.isEmpty) return;
    final id = _takeAttempt();
    if (id == null) return;
    final payload = [
      for (final row in _rows)
        if (_verified.contains(row.id))
          row.verifiedJson(_edits[row.id] ?? row.fields),
    ];
    setState(() {
      _committing = true;
      _clear();
      _phase = _Phase.saving;
    });
    try {
      final receipt = await widget.api.confirmAiIntake(
        id,
        widget.entry,
        payload,
      );
      if (!mounted) return;
      _finish(LabsAiCopy.saved, result: LabsAiExit(receipt: receipt));
    } on LabsApiException catch (error) {
      await _disposeRemote(id);
      if (!mounted) return;
      if (error.code == 'AI_CONSENT_REQUIRED') {
        // Consent stopped being live before the save. The verified
        // payload is gone with the cleared review state, so the
        // honest outcome is Juno C2-14: accept again and re-open
        // the file. Nothing was saved.
        _finish(AiConsentCopy.blocked);
      } else if (error.code == 'LABS_AI_CONFIRM_INVALID' ||
          error.code == 'LABS_AI_NOT_FOUND' ||
          error.code == 'LABS_AI_DISABLED') {
        _finish(
          error.code == 'LABS_AI_DISABLED'
              ? LabsAiCopy.unavailable
              : LabsAiCopy.processingFailed,
        );
      } else {
        // Receipt loss is ambiguous. The parent refreshes the owner list.
        widget.onExit(const LabsAiExit());
      }
    } catch (_) {
      await _disposeRemote(id);
      if (mounted) widget.onExit(const LabsAiExit());
    } finally {
      payload.clear();
    }
  }

  String get _title => switch (_phase) {
    _Phase.consent => AiConsentCopy.title,
    _Phase.review || _Phase.saving => LabsAiCopy.reviewTitle,
    _ => '',
  };

  @override
  Widget build(BuildContext context) {
    final terminal = _phase == _Phase.outcome;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (terminal) {
          widget.onExit(_result);
        } else {
          unawaited(_cancel());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Text(_title),
          actions: [
            if (!terminal &&
                _phase != _Phase.saving &&
                _phase != _Phase.closing)
              TextButton(
                onPressed: _cancel,
                child: const Text(LabsAiCopy.undo),
              ),
            if (terminal)
              IconButton(
                onPressed: () => widget.onExit(_result),
                icon: const Icon(Icons.close),
              ),
          ],
        ),
        body: SafeArea(
          child: switch (_phase) {
            _Phase.consent => AiConsentAcceptanceView(
              api: widget.api,
              blockedNotice: _consentBlocked,
              onAccepted: () => unawaited(
                _pages.isEmpty ? _render() : _dispatch(),
              ),
              onDeclined: () => _finish(AiConsentCopy.declined),
            ),
            _Phase.review => _review(),
            _Phase.outcome => ListView(
              padding: const EdgeInsets.all(16),
              children: [Text(_message), ..._unreadableLines()],
            ),
            _ => const Center(child: CircularProgressIndicator()),
          },
        ),
      ),
    );
  }

  List<Widget> _unreadableLines() => [
    for (final row in _unreadable)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(LabsAiCopy.unreadable(row.analyte, row.anchor.page)),
      ),
  ];

  Widget _review() => Column(
    children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(LabsAiCopy.lab),
            const SizedBox(height: 8),
            const Text(LabsAiCopy.reviewInstructions),
            const SizedBox(height: 12),
            for (final row in _rows) _row(row),
            ..._unreadableLines(),
            if (_excluded.length == _rows.length)
              const Text(LabsAiCopy.allExcluded),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Text(
              LabsAiCopy.counts(
                _verified.length,
                _excluded.length,
                _unreadable.length,
              ),
            ),
            FilledButton(
              onPressed: _verified.isEmpty ? null : _save,
              child: Text(LabsAiCopy.save(_verified.length)),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _row(LabsAiCandidate row) {
    final data = _edits[row.id] ?? row.fields;
    final editing = _editing == row.id;
    final eligible = [
      LabsAiField.panel,
      LabsAiField.analyte,
      LabsAiField.result,
    ].every((field) => data[field]!.trim().isNotEmpty);
    final confirmed = _verified.contains(row.id);
    final excluded = _excluded.contains(row.id);
    final anchor = row.anchor;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: LabCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final field in LabsAiField.values)
              if (editing)
                TextFormField(
                  key: ValueKey((row.id, field)),
                  initialValue: data[field],
                  decoration: const InputDecoration(
                    hintText: LabsAiCopy.missing,
                  ),
                  onChanged: (value) => setState(() {
                    _edits.putIfAbsent(
                      row.id,
                      () => Map.of(row.fields),
                    )[field] = value;
                  }),
                )
              else
                Text(data[field]!.isEmpty ? LabsAiCopy.missing : data[field]!),
            TextButton(
              onPressed: () => setState(() {
                _showSource = _showSource == row.id ? null : row.id;
              }),
              child: Text(LabsAiCopy.anchor(anchor.page)),
            ),
            Text(anchor.snippet),
            if (_showSource == row.id &&
                anchor.page >= 1 &&
                anchor.page <= _pages.length)
              _SourcePage(
                key: ValueKey(row.id),
                bytes: _pages[anchor.page - 1],
                anchor: anchor,
              ),
            Wrap(
              spacing: 6,
              children: [
                OutlinedButton(
                  onPressed: !eligible || confirmed
                      ? null
                      : () => setState(() {
                          _verified.add(row.id);
                          _excluded.remove(row.id);
                          if (editing) _editing = null;
                        }),
                  child: const Text(LabsAiCopy.looksRight),
                ),
                OutlinedButton(
                  onPressed: editing
                      ? null
                      : () => setState(() {
                          _verified.remove(row.id);
                          _excluded.remove(row.id);
                          _editing = row.id;
                        }),
                  child: const Text(LabsAiCopy.fixRow),
                ),
                OutlinedButton(
                  onPressed: excluded
                      ? null
                      : () => setState(() {
                          _verified.remove(row.id);
                          _excluded.add(row.id);
                          if (editing) _editing = null;
                          _edits.remove(row.id);
                        }),
                  child: const Text(LabsAiCopy.leaveOut),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SourcePage extends StatefulWidget {
  final Uint8List bytes;
  final LabsAiAnchor anchor;

  const _SourcePage({super.key, required this.bytes, required this.anchor});

  @override
  State<_SourcePage> createState() => _SourcePageState();
}

class _SourcePageState extends State<_SourcePage> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_decode());
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      try {
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        setState(() => _image = frame.image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      // Rendering is local. The page number and source snippet remain.
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) return const SizedBox.shrink();
    return InteractiveViewer(
      maxScale: 6,
      child: AspectRatio(
        aspectRatio: image.width / image.height,
        child: CustomPaint(painter: _AnchorPainter(image, widget.anchor.box)),
      ),
    );
  }
}

class _AnchorPainter extends CustomPainter {
  final ui.Image image;
  final List<double> box;

  _AnchorPainter(this.image, this.box);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint(),
    );
    if (box.length == 4) {
      canvas.drawRect(
        Rect.fromLTRB(
          box[0] * size.width,
          box[1] * size.height,
          box[2] * size.width,
          box[3] * size.height,
        ),
        Paint()
          ..color = Colors.blue
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _AnchorPainter old) =>
      old.image != image || old.box != box;
}
