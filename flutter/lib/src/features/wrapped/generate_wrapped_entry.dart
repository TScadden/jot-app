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
///
/// Wedge fix (Dec 4, 2026): step (1) is bounded by
/// [wrappedGenerateAggregateTimeout]. The native year read it calls
/// wedged unboundedly on a dense Health Connect store, so the await
/// never returned, `_running` never reset, and the POST never fired.
/// A timeout here behaves exactly like an upload failure — it is
/// swallowed and generation proceeds without fresh device
/// aggregates. The native side carries its own, shorter deadline
/// (75 s) and normally returns partial data before this backstop
/// fires.
const Duration wrappedGenerateAggregateTimeout = Duration(seconds: 90);

/// Ship marker for the bounded generate fix: referenced by the gate
/// code below so it compiles into the shipped binary and can be
/// grepped from libapp.so to prove the fix is in a build.
///
/// This follows the PR #248 Labs pattern (`labs_feature_v1`): a bare
/// const whose only use is a compile-time-known `isNotEmpty` check
/// is const-folded by AOT and never materializes in libapp.so. The
/// marker therefore flows through [WrappedGenerateBoundedDecision] —
/// a runtime instance getter + `toString()` interpolation on an
/// object the generate path creates and stores on every run.
const String wrappedGenerateBoundedMarker = 'wrapped_generate_bounded_v1';

/// The outcome of one bounded generate run: whether the aggregate
/// pre-step timed out, and the ship marker that produced it. This
/// is the Wrapped analogue of `LabsGateDecision` — a small runtime
/// object created on the shipped generate path, so its [marker]
/// getter and [toString] are runtime code, not const-foldable
/// expressions.
class WrappedGenerateBoundedDecision {
  /// True when the aggregate pre-step hit
  /// [wrappedGenerateAggregateTimeout] and generation proceeded
  /// without fresh device aggregates.
  final bool aggregateTimedOut;

  const WrappedGenerateBoundedDecision({required this.aggregateTimedOut});

  /// The feature that produced this decision — the ship marker,
  /// referenced here so the string is part of the shipped code
  /// path (binary marker gate). Mirrors `LabsGateDecision.marker`,
  /// which returns `labsFeatureMarker`.
  String get marker => wrappedGenerateBoundedMarker;

  /// Whether generation may proceed to the generate-dev POST:
  /// EXACTLY `wrappedGenerateBoundedMarker.isNotEmpty`, evaluated
  /// through the runtime [marker] getter instead of directly on
  /// the const, so the AOT compiler cannot fold it away. Bounded
  /// generation always proceeds — a timed-out (or failed) upload
  /// degrades, it never blocks the POST.
  bool get proceed => marker.isNotEmpty;

  @override
  String toString() => 'WrappedGenerateBoundedDecision($marker '
      'aggregateTimedOut=$aggregateTimedOut proceed=$proceed)';
}

/// Records the [WrappedGenerateBoundedDecision] for every generate
/// run. Storing the decision here is what keeps its runtime
/// [WrappedGenerateBoundedDecision.marker] path — and therefore the
/// `wrapped_generate_bounded_v1` string — reachable from the shipped
/// generate code, instead of const-folded away (the PR #248 lesson).
abstract final class WrappedGenerateBoundedGate {
  /// The most recent bounded-run decision, recorded on every tap
  /// that reaches the POST step.
  static WrappedGenerateBoundedDecision? lastDecision;

  static WrappedGenerateBoundedDecision record({
    required bool aggregateTimedOut,
  }) {
    final decision =
        WrappedGenerateBoundedDecision(aggregateTimedOut: aggregateTimedOut);
    lastDecision = decision;
    return decision;
  }
}

class GenerateWrappedEntry extends StatefulWidget {
  final TabsBackend? backend;
  final WrappedDeviceAggregateSync? aggregateSync;
  final SessionStore? sessionStore;

  /// Bound on the aggregate-upload pre-step. Defaults to
  /// [wrappedGenerateAggregateTimeout] (90 s, above the native
  /// 75 s deadline so the native partial return normally wins);
  /// tests inject a short bound to prove the unwedge without
  /// waiting out the real one.
  final Duration aggregateUploadTimeout;

  const GenerateWrappedEntry({
    super.key,
    this.backend,
    this.aggregateSync,
    this.sessionStore,
    this.aggregateUploadTimeout = wrappedGenerateAggregateTimeout,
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
      _status = 'Reading your year from Health Connect…';
      _statusIsError = false;
    });
    final year = DateTime.now().year;
    try {
      // On-demand device aggregates (§6): best-effort; a failure
      // here never blocks generation. The pre-step is BOUNDED
      // (wedge fix, Dec 4, 2026): a wedged native year read must
      // degrade exactly like an upload failure — swallowed, and
      // the POST below still fires — never wedge `_running`.
      var aggregateTimedOut = false;
      try {
        final email =
            await (widget.sessionStore ?? SessionStore()).readEmail();
        if (email != null && email.trim().isNotEmpty) {
          try {
            await (widget.aggregateSync ?? WrappedDeviceAggregateSync())
                .maybeUpload(ownerEmail: email, year: year, force: true)
                .timeout(widget.aggregateUploadTimeout);
          } on TimeoutException {
            aggregateTimedOut = true;
          } catch (_) {}
        }
      } catch (_) {}

      // Runtime-reachable ship-marker decision (PR #248 pattern):
      // recorded on every run that reaches the POST step, and the
      // POST is gated through its runtime `proceed` getter.
      final decision = WrappedGenerateBoundedGate.record(
          aggregateTimedOut: aggregateTimedOut);
      if (!mounted) return;
      if (!decision.proceed) {
        setState(() {
          _running = false;
          _status = 'Generate Wrapped failed.';
          _statusIsError = true;
        });
        return;
      }
      setState(() {
        _status = 'Generating…';
        _statusIsError = false;
      });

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
