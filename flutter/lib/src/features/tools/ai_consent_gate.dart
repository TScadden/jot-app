// One-time first-use AI consent — the acceptance screen, the gate
// helper, and the Settings AI section (Juno JUNO-CONSENT-COPY.md;
// founder decision 2026-12-05-ai-consent-one-time-first-use).
//
// The acceptance is shown ONCE, the first time a signed-in user
// invokes any AI feature, and blocks the action until the user
// accepts or declines. The server records the receipt and enforces
// it on every AI route; this UI is the display half of that gate.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/ai_consent_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_strings.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// The acceptance content (Juno C2-01…C2-06): title, one-time
/// framing, the canonical body, and the accept / decline actions.
/// Shared by the standalone [AiConsentScreen] and the Labs AI
/// intake flow's consent phase. [blockedNotice] shows Juno C2-14
/// above the title when a live action was refused because the
/// receipt on record is no longer live.
class AiConsentAcceptanceView extends StatefulWidget {
  final LabsApi api;
  final bool blockedNotice;
  final void Function() onAccepted;
  final void Function() onDeclined;

  const AiConsentAcceptanceView({
    super.key,
    required this.api,
    this.blockedNotice = false,
    required this.onAccepted,
    required this.onDeclined,
  });

  @override
  State<AiConsentAcceptanceView> createState() =>
      _AiConsentAcceptanceViewState();
}

class _AiConsentAcceptanceViewState extends State<AiConsentAcceptanceView> {
  bool _busy = false;

  Future<void> _accept() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final status = await widget.api.acceptAiConsent();
      if (!mounted) return;
      if (status.accepted) {
        widget.onAccepted();
      } else {
        // No ruled string covers a failed acceptance; the buttons
        // simply re-enable and the user can retry or decline.
        setState(() => _busy = false);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.blockedNotice) ...[
          const Text(AiConsentCopy.blocked),
          const SizedBox(height: 12),
        ],
        const Text(
          AiConsentCopy.title,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        const Text(AiConsentCopy.framing),
        const SizedBox(height: 12),
        for (final paragraph in AiConsentCopy.body.split('\n\n')) ...[
          Text(paragraph),
          const SizedBox(height: 12),
        ],
        OutlinedButton(
          onPressed: _busy ? null : _accept,
          child: const Text(AiConsentCopy.accept),
        ),
        OutlinedButton(
          onPressed: _busy ? null : widget.onDeclined,
          child: const Text(AiConsentCopy.decline),
        ),
      ],
    );
  }
}

/// The standalone acceptance screen (Settings accept-later path and
/// the generic gate helper). Pops true only when a live acceptance
/// was recorded; declining shows Juno C2-06 and pops false.
class AiConsentScreen extends StatefulWidget {
  final LabsApi api;
  final bool blockedNotice;

  const AiConsentScreen({
    super.key,
    required this.api,
    this.blockedNotice = false,
  });

  @override
  State<AiConsentScreen> createState() => _AiConsentScreenState();
}

class _AiConsentScreenState extends State<AiConsentScreen> {
  bool _declined = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AiConsentCopy.title)),
      body: SafeArea(
        child: _declined
            ? ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Text(AiConsentCopy.declined),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Close'),
                  ),
                ],
              )
            : AiConsentAcceptanceView(
                api: widget.api,
                blockedNotice: widget.blockedNotice,
                onAccepted: () => Navigator.of(context).pop(true),
                onDeclined: () => setState(() => _declined = true),
              ),
      ),
    );
  }
}

/// The gate every AI entry point calls first: true when a live
/// acceptance is on record (already, or recorded on this screen);
/// false when the user declines or the state cannot be read.
Future<bool> ensureAiConsent(
  BuildContext context, {
  required LabsApi api,
}) async {
  final AiConsentStatus status;
  try {
    status = await api.aiConsentStatus();
  } catch (_) {
    return false;
  }
  if (status.accepted) return true;
  if (!context.mounted) return false;
  final accepted = await Navigator.of(context).push<bool>(
    MaterialPageRoute(builder: (_) => AiConsentScreen(api: api)),
  );
  return accepted == true;
}

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _consentDateLabel(String? iso) {
  final parsed = iso == null ? null : DateTime.tryParse(iso);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  return '${_months[local.month - 1]} ${local.day}, ${local.year}';
}

/// The Settings AI section (Juno C2-07…C2-13): live consent state,
/// the withdrawal path (immediate, recorded, server-enforced), and
/// the accept-later path for the not-accepted state.
class AiConsentSettingsCard extends StatefulWidget {
  final LabsApi api;

  const AiConsentSettingsCard({super.key, required this.api});

  @override
  State<AiConsentSettingsCard> createState() => _AiConsentSettingsCardState();
}

class _AiConsentSettingsCardState extends State<AiConsentSettingsCard> {
  AiConsentStatus? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final status = await widget.api.aiConsentStatus();
      if (mounted) setState(() => _status = status);
    } catch (_) {
      // The section renders the not-accepted state on any failure;
      // the server gate is the enforcement point either way.
    }
  }

  Future<void> _withdraw() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          AiConsentCopy.withdraw,
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        content: Text(
          AiConsentCopy.withdrawBody,
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(AiConsentCopy.withdraw),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final status = await widget.api.withdrawAiConsent();
      if (!mounted) return;
      setState(() {
        _status = status;
        _busy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text(AiConsentCopy.withdrawn)),
      );
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewTerms() async {
    final accepted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => AiConsentScreen(api: widget.api)),
    );
    if (accepted == true) unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final accepted = status?.accepted ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AiConsentCopy.sectionTitle,
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          accepted
              ? AiConsentCopy.acceptedOn(
                  _consentDateLabel(status?.acceptedAt),
                )
              : AiConsentCopy.notAccepted,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 8),
        if (accepted)
          OutlinedButton(
            onPressed: _busy ? null : _withdraw,
            child: const Text(AiConsentCopy.withdraw),
          )
        else
          OutlinedButton(
            onPressed: _busy ? null : _reviewTerms,
            child: const Text(AiConsentCopy.reviewTerms),
          ),
      ],
    );
  }
}
