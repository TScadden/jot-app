import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Labs (DRAFT) — shared building blocks for the Labs screens, matched
/// to the approved mocks (docs/design/*.html): 18dp-radius cards with
/// a primary@15% border, 12sp letter-spaced section labels, flag chips
/// (LOW amber, HIGH / ABNORMAL / CRITICAL red).
///
/// Display-only: a chip renders ONLY the lab's own printed flag
/// ([LabResultRow.flag]); nothing here compares a value to a range.

Color labFlagColor(LabFlag f) =>
    f == LabFlag.low || f == LabFlag.criticalLow
        ? NotelColors.warning
        : NotelColors.error;

class LabFlagChip extends StatelessWidget {
  final LabFlag flag;
  final double fontSize;
  const LabFlagChip(this.flag, {super.key, this.fontSize = 9.5});

  @override
  Widget build(BuildContext context) {
    final c = labFlagColor(flag);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        flag.chipLabel,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          color: c,
        ),
      ),
    );
  }
}

class LabCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  const LabCard({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.tint,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: tint ?? NotelColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NotelColors.primary.withValues(alpha: 0.15)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class LabSectionLabel extends StatelessWidget {
  final String text;
  final Widget? leading;
  const LabSectionLabel(this.text, {super.key, this.leading});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 10),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 7)],
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
                color: NotelColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "Range 30.0-100.0 ng/mL" — the interval exactly as printed. Units
/// are appended only when the printed interval does not already carry
/// them (mock: "Range 30.0–100.0 ng/mL"). Multi-line intervals keep
/// their printed lines.
String labRangeText(LabResultRow r) {
  final ref = r.referenceInterval.trim();
  if (ref.isEmpty) return '';
  final withUnits = r.units.isNotEmpty && !ref.contains(r.units) && !ref.contains('\n')
      ? '$ref ${r.units}'
      : ref;
  return LabsCopy.rangeLine(withUnits);
}

/// Report title for list cards / landed step (DRAFT-STATUS D-g: LabCorp
/// prints no report name; derived from the parse).
String labReportTitle(List<String> panelNames) {
  if (panelNames.isEmpty) return 'LabCorp';
  if (panelNames.length == 1) return panelNames.single;
  return LabsCopy.panelsTitle(panelNames.length);
}

/// One analyte row (detail mock): name + flag chip, printed range,
/// value + units, previous result + date.
class LabResultTile extends StatelessWidget {
  final LabResultRow row;
  final VoidCallback? onTap;
  final bool showTrendIcon;
  final bool tinted;
  const LabResultTile({
    super.key,
    required this.row,
    this.onTap,
    this.showTrendIcon = false,
    this.tinted = false,
  });

  @override
  Widget build(BuildContext context) {
    final flag = row.flag;
    final range = labRangeText(row);
    final prev = row.prevResultLiteral != null && row.prevResultDate != null
        ? LabsCopy.previousLine(
            row.prevResultLiteral!, formatLabDate(row.prevResultDate!))
        : LabsCopy.noPrevious;
    final content = Container(
      color: tinted && flag != null
          ? labFlagColor(flag).withValues(alpha: 0.05)
          : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Text(
                      row.analyteName,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    if (flag != null) LabFlagChip(flag),
                  ],
                ),
                if (range.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    range,
                    style: TextStyle(
                        fontSize: 11.5, color: NotelColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: row.resultLiteral,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                  if (row.units.isNotEmpty)
                    TextSpan(
                      text: ' ${row.units}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 2),
              Text(
                prev,
                style:
                    TextStyle(fontSize: 11, color: NotelColors.textSecondary),
              ),
            ],
          ),
          if (showTrendIcon) ...[
            const SizedBox(width: 8),
            Icon(Icons.trending_up,
                size: 19,
                color: NotelColors.primary,
                semanticLabel: LabsCopy.trendTitle),
          ],
        ],
      ),
    );
    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}

/// Rows separated by hairlines inside one card.
class LabRowsCard extends StatelessWidget {
  final List<Widget> rows;
  const LabRowsCard({super.key, required this.rows});

  @override
  Widget build(BuildContext context) {
    return LabCard(
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                  height: 1,
                  thickness: 1,
                  color: Colors.white.withValues(alpha: 0.05)),
            rows[i],
          ],
        ],
      ),
    );
  }
}

/// Small print at the bottom of Labs screens (LEGAL-CHECK §4).
class LabsDisclaimer extends StatelessWidget {
  final bool includeOwnResults;
  const LabsDisclaimer({super.key, this.includeOwnResults = false});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        fontSize: 11.5, height: 1.4, color: NotelColors.textSecondary);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(LabsCopy.disclaimerDisplayOnly, style: style),
          const SizedBox(height: 4),
          Text(LabsCopy.disclaimerCareTeam, style: style),
          if (includeOwnResults) ...[
            const SizedBox(height: 4),
            Text(LabsCopy.disclaimerOwnResults, style: style),
          ],
        ],
      ),
    );
  }
}

/// A saved copy is useful offline, but is never a current sharing
/// decision. Cached read-only screens keep this notice visible until
/// a successful live refresh.
class LabsSavedViewBanner extends StatelessWidget {
  final bool refreshing;
  final VoidCallback onRetry;
  const LabsSavedViewBanner({
    super.key,
    required this.refreshing,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Row(children: [
          Icon(Icons.cloud_off_outlined,
              size: 18, color: NotelColors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              refreshing
                  ? 'Showing saved data · refreshing…'
                  : 'Showing saved data · could not refresh',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ),
          if (!refreshing)
            TextButton(onPressed: onRetry, child: const Text(LabsCopy.retry)),
        ]),
      );
}
