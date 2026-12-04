import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'wrapped_device_aggregates.dart';
import 'wrapped_models.dart';
import 'wrapped_viewer.dart';

/// Developer Terminal "Generate Wrapped" entry (SPEC dev-area
/// ruling, ACCEPTANCE G-1..G-3), modelled on [NudgeSelfTestEntry].
///
/// Placement fence — identical to the nudge entry's: this renders
/// ONLY when the caller gates it on the signed-in account's pulled
/// `dev_access` flag (the Developer Terminal's debug page). That
/// gate is a display convenience, NOT the security: the endpoint
/// re-checks server-side and answers 403 for non-dev accounts,
/// which surfaces here as a plain error.
///
/// What a tap does: (1) computes + uploads the on-device Health
/// Connect aggregates on demand (DESIGN §6's dev-flow trigger —
/// failure-silent, generation proceeds either way); (2) POSTs
/// generate-dev, which runs the REAL pipeline (the same generation
/// function as the NYE tick, G-2); (3) opens the viewer on the
/// returned payload. A partial-year deck is framed by the payload
/// itself — no special client framing.
class GenerateWrappedEntry extends StatefulWidget {
  final TabsBackend? backend;
  final WrappedDeviceAggregateSync? aggregateSync;
  final SessionStore? sessionStore;

  const GenerateWrappedEntry({
    super.key,
    this.backend,
    this.aggregateSync,
    this.sessionStore,
  });

  TabsBackend get _backend => backend ?? TabsBackend();

  @override
  State<GenerateWrappedEntry> createState() => _GenerateWrappedEntryState();
}

class _GenerateWrappedEntryState extends State<GenerateWrappedEntry> {
  bool _running = false;
  String? _status;
  bool _statusIsError = false;

  Future<void> _onTap() async {
    if (_running) return;
    setState(() {
      _running = true;
      _status = null;
      _statusIsError = false;
    });
    final year = DateTime.now().year;
    try {
      // On-demand device aggregates (§6): best-effort; a failure
      // here never blocks generation.
      try {
        final email =
            await (widget.sessionStore ?? SessionStore()).readEmail();
        if (email != null && email.trim().isNotEmpty) {
          await (widget.aggregateSync ?? WrappedDeviceAggregateSync())
              .maybeUpload(ownerEmail: email, year: year, force: true);
        }
      } catch (_) {}

      final result = await widget._backend.generateWrappedDev(year);
      if (!mounted) return;
      final body = result.body;
      WrappedPayload? payload;
      if (result.statusCode == 200 && body != null) {
        final inner = body['cards'] is List
            ? body
            : (body['payload'] is Map<String, dynamic>
                ? body['payload'] as Map<String, dynamic>
                : body);
        final parsed = WrappedPayload.fromJson(inner);
        if (parsed.cards.isNotEmpty) payload = parsed;
      }
      if (payload == null) {
        setState(() {
          _running = false;
          _statusIsError = true;
          _status = result.statusCode == 403
              ? 'Generate Wrapped failed (HTTP 403).'
              : result.statusCode == null
                  ? 'Generate Wrapped failed.'
                  : 'Generate Wrapped failed (HTTP ${result.statusCode}).';
        });
        return;
      }
      setState(() {
        _running = false;
        _status = 'Wrapped generated — opening your deck.';
        _statusIsError = false;
      });
      await WrappedViewerScreen.show(context, payload: payload);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _status = 'Generate Wrapped failed.';
        _statusIsError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Generate Wrapped',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Dev only. Runs the real Wrapped pipeline for your '
          'account and opens the deck.',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            key: const Key('generateWrappedButton'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: _running ? null : () => unawaited(_onTap()),
            child: const Text('Generate Wrapped'),
          ),
        ),
        if (_status != null) ...[
          const SizedBox(height: 8),
          Text(
            _status!,
            key: const Key('generateWrappedStatus'),
            style: TextStyle(
              color: _statusIsError
                  ? NotelColors.error
                  : NotelColors.textPrimary,
              fontSize: 13,
            ),
          ),
        ],
      ],
    );
  }
}
