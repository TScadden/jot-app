import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_ai_integration_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_integration_copy.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_gate.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Labs AI Integration (SPEC §3d) — the "About this test" sheet.
///
/// One tap sends exactly one confirmed result to
/// POST /api/labs/results/:id/about. On success the sheet renders
/// the payload in the ruled order: the framing lines (I-30/I-31/
/// I-32) at the top, the restatement (I-33 heading + the stored
/// fields), the education part (I-34), the questions part (I-35),
/// and the closing line (I-36) at the end — all from the payload,
/// never composed client-side.
///
/// On ANY error the sheet shows ONLY I-29 — no partial content,
/// no error detail. The one exception path is 403
/// AI_CONSENT_REQUIRED: it routes through the app's existing AI
/// consent gate ([ensureAiConsent]); a recorded acceptance
/// retries the tap once, and any other outcome shows I-29.
class LabsAboutTestSheet extends StatefulWidget {
  final LabsApi api;
  final String resultId;
  const LabsAboutTestSheet({
    super.key,
    required this.api,
    required this.resultId,
  });

  @override
  State<LabsAboutTestSheet> createState() => _LabsAboutTestSheetState();
}

/// Opens the About sheet for one result row.
Future<void> showLabsAboutTestSheet(
  BuildContext context, {
  required LabsApi api,
  required String resultId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: NotelColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => LabsAboutTestSheet(api: api, resultId: resultId),
  );
}

class _LabsAboutTestSheetState extends State<LabsAboutTestSheet> {
  AboutTestExplanation? _explanation;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final explanation = await widget.api.aboutTest(widget.resultId);
      if (!mounted) return;
      setState(() => _explanation = explanation);
    } on LabsIntegrationException catch (e) {
      if (e.code != 'AI_CONSENT_REQUIRED') {
        if (mounted) setState(() => _failed = true);
        return;
      }
      // 403: route through the existing one-time AI consent
      // gate. Acceptance retries the tap exactly once; decline
      // or an unreadable consent state shows I-29 only.
      if (!mounted) return;
      final accepted = await ensureAiConsent(context, api: widget.api);
      if (!mounted) return;
      if (!accepted) {
        setState(() => _failed = true);
        return;
      }
      try {
        final explanation = await widget.api.aboutTest(widget.resultId);
        if (!mounted) return;
        setState(() => _explanation = explanation);
      } catch (_) {
        if (mounted) setState(() => _failed = true);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: _failed
            ? const Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  LabsIntegrationCopy.aboutFailure,
                  key: ValueKey('labs_about_failure'),
                ),
              )
            : _explanation == null
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : AboutTestExplanationView(explanation: _explanation!),
      ),
    );
  }
}

/// The successful explanation, rendered from the payload alone:
/// framing first, then the three headed parts, then closing.
class AboutTestExplanationView extends StatelessWidget {
  final AboutTestExplanation explanation;
  const AboutTestExplanationView({super.key, required this.explanation});

  @override
  Widget build(BuildContext context) {
    final e = explanation;
    final r = e.restated;
    final headingStyle = TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w700,
        color: NotelColors.textPrimary);
    final bodyStyle =
        TextStyle(fontSize: 13.5, height: 1.45, color: NotelColors.textPrimary);
    final mutedStyle =
        TextStyle(fontSize: 12.5, height: 1.45, color: NotelColors.textSecondary);
    return ListView(
      key: const ValueKey('labs_about_content'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      children: [
        Text(e.intro, style: bodyStyle),
        const SizedBox(height: 8),
        Text(e.disclaimer, style: mutedStyle),
        const SizedBox(height: 4),
        Text(e.notMeaning, style: mutedStyle),
        const SizedBox(height: 18),
        Text(e.restatedHeading, style: headingStyle),
        const SizedBox(height: 6),
        Text(r.analyteName,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary)),
        const SizedBox(height: 2),
        Text(
          '${r.resultLiteral}${r.units != null ? ' ${r.units}' : ''}',
          style: bodyStyle,
        ),
        if (r.flag != null) Text('Flag: ${r.flag}', style: mutedStyle),
        if (r.referenceInterval != null)
          Text('Reference range: ${r.referenceInterval}',
              style: mutedStyle),
        if (r.source != null) Text('Source: ${r.source}', style: mutedStyle),
        if (r.drawDate != null)
          Text('Drawn ${r.drawDate}', style: mutedStyle),
        if (r.reportedDate != null)
          Text('Reported ${r.reportedDate}', style: mutedStyle),
        const SizedBox(height: 18),
        Text(e.educationHeading, style: headingStyle),
        const SizedBox(height: 6),
        Text(e.education, style: bodyStyle),
        const SizedBox(height: 18),
        Text(e.questionsHeading, style: headingStyle),
        const SizedBox(height: 6),
        for (final q in e.questions) ...[
          Text(q, style: bodyStyle),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 12),
        Text(e.closing, style: bodyStyle),
      ],
    );
  }
}
