import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/weekly_report_v2.dart';

/// Designed Report package — the in-app report view.
///
/// Renders the SAME design as the designed PDF (real scorecard
/// table, drawn charts, real grids, finding cards, the ruled
/// 16-section topical order, one box per section with hairline
/// dividers and no inner boxes), themed by the APP'S CURRENT
/// mode: Light mode renders the light design (white page,
/// #0B5FA5 accents), Dark mode the dark design (#080E1A page,
/// #9D94FF accents, #101623 cards). This replaces the plain-text
/// mirror page (_ReportMirrorPage), which is retired.

/// The designed view's palette for one brightness.
class DesignedReportPalette {
  final Color page;
  final Color card;
  final Color accent;
  final Color text;
  final Color muted;
  final Color hairline;
  final Color better;
  final Color worse;
  final Color same;
  const DesignedReportPalette({
    required this.page,
    required this.card,
    required this.accent,
    required this.text,
    required this.muted,
    required this.hairline,
    required this.better,
    required this.worse,
    required this.same,
  });

  factory DesignedReportPalette.of(Brightness brightness) =>
      brightness == Brightness.light
          ? const DesignedReportPalette(
              page: Color(0xFFFFFFFF),
              card: Color(0xFFFFFFFF),
              accent: Color(0xFF0B5FA5),
              text: Color(0xFF1A1D21),
              muted: Color(0xFF5B6672),
              hairline: Color(0xFFD9E1EA),
              better: Color(0xFF1E7B34),
              worse: Color(0xFFB3261E),
              same: Color(0xFF5B6672),
            )
          : const DesignedReportPalette(
              page: Color(0xFF080E1A),
              card: Color(0xFF101623),
              accent: Color(0xFF9D94FF),
              text: Color(0xFFF5F5F7),
              muted: Color(0xFF9A9AA3),
              hairline: Color(0xFF26314A),
              better: Color(0xFF4CAF50),
              worse: Color(0xFFFF6B6B),
              same: Color(0xFF9A9AA3),
            );
}

/// The designed report as a scrollable column of section boxes.
/// Purely presentational: every string comes from the report's
/// own computedMetrics.
class DesignedReportView extends StatelessWidget {
  final ComputedMetrics metrics;

  /// Focus correction (ACCEPTANCE §5): invoked with the labels
  /// the user picked in the correction sheet. Null hides the
  /// correction affordance (e.g. in tests of the pure view).
  final Future<void> Function(List<String> labels)? onFocusCorrection;

  const DesignedReportView({
    super.key,
    required this.metrics,
    this.onFocusCorrection,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final pal = DesignedReportPalette.of(brightness);
    final m = metrics;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(m.snapshotTitle,
            style: TextStyle(
                color: pal.text, fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(m.rangeLabelText,
            style: TextStyle(color: pal.muted, fontSize: 12)),
        const SizedBox(height: 8),
        Container(height: 2, color: pal.accent),
        const SizedBox(height: 16),
        ..._sections(context, pal),
      ],
    );
  }

  Widget _section(
      DesignedReportPalette pal, String title, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: pal.card,
        border: Border.all(color: pal.hairline),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  color: pal.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _divider(DesignedReportPalette pal) => Container(
        height: 0.7,
        color: pal.hairline,
        margin: const EdgeInsets.symmetric(vertical: 7),
      );

  Widget _body(DesignedReportPalette pal, String text, {bool bold = false}) =>
      Text(text,
          style: TextStyle(
              color: pal.text,
              fontSize: 13.5,
              height: 1.4,
              fontWeight: bold ? FontWeight.w700 : FontWeight.normal));

  Widget _muted(DesignedReportPalette pal, String text) => Text(text,
      style: TextStyle(color: pal.muted, fontSize: 12, height: 1.4));

  List<Widget> _sections(BuildContext context, DesignedReportPalette pal) {
    final m = metrics;
    final out = <Widget>[];

    // 1 — Patient summary (+ the printed focus line and its
    // correction affordance).
    if (m.patientSummaryFacts.isNotEmpty ||
        m.currentMedications.isNotEmpty ||
        m.focus.isPresent) {
      out.add(_section(pal, 'Patient summary', [
        for (final (label, text) in m.patientSummaryFacts) ...[
          _muted(pal, label.toUpperCase()),
          _body(pal, text),
          const SizedBox(height: 8),
        ],
        if (m.currentMedications.isNotEmpty) ...[
          _muted(pal, 'Current medications and supplements'),
          const SizedBox(height: 3),
          for (final med in m.currentMedications) _body(pal, med.designedLine),
          const SizedBox(height: 8),
        ],
        if (m.focus.isPresent) ...[
          Text(m.focus.printedLine,
              style: TextStyle(
                  color: pal.text,
                  fontSize: 13.5,
                  fontStyle: FontStyle.italic,
                  height: 1.4)),
          if (onFocusCorrection != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('report_focus_correction'),
                onPressed: () => _openFocusCorrection(context, pal),
                child: Text('Not right? Change focus',
                    style: TextStyle(color: pal.accent, fontSize: 13)),
              ),
            ),
        ],
      ]));
    }

    // 2 — Verdict. The disclaimer prints exactly once, inside
    // this block (Ruling 1.4 — Juno F1), matching the server.
    out.add(_section(pal, 'Verdict', [
      Text(m.headline,
          style: TextStyle(
              color: pal.text, fontSize: 16, fontWeight: FontWeight.w800)),
      if (m.supportingPassage.isNotEmpty) ...[
        const SizedBox(height: 5),
        _body(pal, m.supportingPassage),
      ],
      const SizedBox(height: 5),
      _body(pal, m.tallySentence),
      const SizedBox(height: 7),
      _muted(pal, m.disclaimerText),
    ]));

    // 3 — Improvements and areas of concern.
    final imp = designedImprovements(m);
    if (!imp.isEmpty) {
      out.add(_section(pal, 'Improvements and areas of concern', [
        _body(pal, 'Improvements', bold: true),
        const SizedBox(height: 4),
        for (final line in imp.better) _body(pal, '- $line'),
        if (imp.better.isEmpty) _muted(pal, 'Nothing stood out.'),
        const SizedBox(height: 10),
        _body(pal, 'Areas of concern', bold: true),
        const SizedBox(height: 4),
        for (final line in imp.worse) _body(pal, '- $line'),
        if (imp.worse.isEmpty) _muted(pal, 'Nothing stood out.'),
      ]));
    }

    // 4 — Scorecard: a real table with a visual trend indicator.
    if (m.scorecard.isNotEmpty) {
      out.add(_section(pal, 'Scorecard', [
        Table(
          // Mirrors the PDF scorecard (Vera C5): His normal gets
          // the widest data column so its long strings wrap
          // inside the cell.
          columnWidths: const {
            0: FlexColumnWidth(2.0),
            1: FlexColumnWidth(1.2),
            2: FlexColumnWidth(1.2),
            3: FlexColumnWidth(1.8),
            4: FlexColumnWidth(1.3),
          },
          children: [
            TableRow(children: [
              for (final h in [
                'Metric',
                m.periodColumnHeader,
                m.priorColumnHeader,
                'His normal',
                'Trend',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(h,
                      style: TextStyle(
                          color: pal.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                ),
            ]),
            for (final def in weeklyV2ScorecardRows)
              if (m.rowByKey(def.key) case final row?)
                TableRow(
                  decoration: BoxDecoration(
                      border: Border(
                          bottom:
                              BorderSide(color: pal.hairline, width: 0.5))),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(row.label,
                                style: TextStyle(
                                    color: pal.text,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700)),
                            Text(def.betterWhen,
                                style:
                                    TextStyle(color: pal.muted, fontSize: 10)),
                          ]),
                    ),
                    for (final cell in [
                      row.period.display,
                      row.prior.display,
                      row.displayNormal.display,
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(cell,
                            style: TextStyle(color: pal.text, fontSize: 12.5)),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: _trendChip(pal, row.trend),
                    ),
                  ],
                ),
          ],
        ),
        const SizedBox(height: 6),
        _muted(pal, m.normalNoteText ?? weeklyV2NormalNote),
        if (m.allTimeNoteText != null) _muted(pal, m.allTimeNoteText!),
      ]));
    }

    // 5 — Long-term trends.
    if (m.longTermTrends.isNotEmpty) {
      out.add(_section(pal, 'Long-term trends', [
        Table(
          columnWidths: const {
            0: FlexColumnWidth(2),
            1: FlexColumnWidth(1.3),
            2: FlexColumnWidth(1.3),
            3: FlexColumnWidth(1.1),
          },
          children: [
            TableRow(children: [
              for (final h in [
                'Metric',
                m.longTermEarlierLabel,
                m.longTermRecentLabel,
                'Direction',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(h,
                      style: TextStyle(
                          color: pal.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                ),
            ]),
            for (final r in m.longTermTrends)
              TableRow(
                decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: pal.hairline, width: 0.5))),
                children: [
                  for (final v in [r.metric, r.earlier, r.recent, r.direction])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(v,
                          style: TextStyle(color: pal.text, fontSize: 12.5)),
                    ),
                ],
              ),
          ],
        ),
      ]));
    }

    // 6 — Charts: drawn, never text.
    final seriesList = m.chartSeriesList;
    if (seriesList.isNotEmpty) {
      out.add(_section(pal, 'Charts', [
        for (var i = 0; i < seriesList.length; i++) ...[
          if (i > 0) _divider(pal),
          _body(pal, seriesList[i].title, bold: true),
          if (seriesList[i].normalDisplay.isNotEmpty ||
              seriesList[i].normalRef != null)
            _muted(pal,
                'His usual: ${seriesList[i].normalDisplay.isNotEmpty ? seriesList[i].normalDisplay : seriesList[i].formatValue(seriesList[i].normalRef!)}'),
          const SizedBox(height: 4),
          SizedBox(
            height: 104,
            child: CustomPaint(
              painter: _ReportChartPainter(seriesList[i], pal),
              size: const Size(double.infinity, 104),
            ),
          ),
        ],
      ]));
    }

    // 7 — Grid.
    out.addAll(_gridSections(pal));

    // 8 — Notable days.
    if (m.notableDays.isNotEmpty) {
      out.add(_section(pal, 'Notable days', [
        for (var i = 0; i < m.notableDays.length; i++) ...[
          if (i > 0) _divider(pal),
          _body(pal, m.notableDays[i].line),
        ],
      ]));
    }

    // 9 — What medication changed: a real grid.
    {
      final children = <Widget>[];
      if (m.medChangesInWindow.isEmpty) {
        children.add(_body(pal, m.noChangesText));
        final recent = m.mostRecentChangeLine;
        if (recent != null) {
          children.add(const SizedBox(height: 4));
          children.add(_body(pal, recent));
        }
      } else {
        final shown = m.medChangesInWindow.length > 12
            ? m.medChangesInWindow.sublist(m.medChangesInWindow.length - 12)
            : m.medChangesInWindow;
        children.add(Table(
          columnWidths: const {
            0: FlexColumnWidth(1),
            1: FlexColumnWidth(3.2),
            2: FlexColumnWidth(1),
          },
          children: [
            TableRow(children: [
              for (final h in ['Date', 'Change', 'Status'])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(h,
                      style: TextStyle(
                          color: pal.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                ),
            ]),
            for (final c in shown)
              TableRow(
                decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: pal.hairline, width: 0.5))),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(shortDateLabel(c.changeDate),
                        style: TextStyle(color: pal.text, fontSize: 12.5)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(medChangePhrase(c),
                        style: TextStyle(color: pal.text, fontSize: 12.5)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(c.kind == 'stop' ? 'Stopped' : 'Current',
                        style: TextStyle(color: pal.text, fontSize: 12.5)),
                  ),
                ],
              ),
          ],
        ));
        final unlisted = m.medChangesInWindow.length - shown.length;
        if (unlisted > 0) {
          final where = m.isAllTime ? 'on record' : 'in this period';
          children.add(const SizedBox(height: 5));
          children.add(_muted(
              pal,
              unlisted == 1
                  ? 'And 1 earlier change $where is not listed here.'
                  : 'And $unlisted earlier changes $where are not listed here.'));
        }
      }
      final appt = m.nextAppointmentLine;
      if (appt != null) {
        children.add(const SizedBox(height: 5));
        children.add(_body(pal, appt));
      }
      out.add(_section(pal, m.changedSectionTitle, children));
    }

    // 10 — Medication and intervention analysis.
    if (m.currentMedications.isNotEmpty || m.medAnalysis.isNotEmpty) {
      out.add(_section(pal, 'Medication and intervention analysis', [
        if (m.currentMedications.isNotEmpty) ...[
          _muted(pal, 'Current medications and supplements'),
          const SizedBox(height: 3),
          for (final med in m.currentMedications) _body(pal, med.designedLine),
        ],
        if (m.medAnalysis.isNotEmpty) ...[
          if (m.currentMedications.isNotEmpty) _divider(pal),
          for (var i = 0; i < m.medAnalysis.length; i++) ...[
            if (i > 0) _divider(pal),
            _body(pal, m.medAnalysis[i].titleLine, bold: true),
            if (m.medAnalysis[i].startedOrChanged.isNotEmpty)
              _body(pal, m.medAnalysis[i].startedOrChanged),
            if (m.medAnalysis[i].picture.isNotEmpty)
              _body(pal, m.medAnalysis[i].picture),
            if (m.medAnalysis[i].overlap.isNotEmpty)
              _body(pal, m.medAnalysis[i].overlap),
          ],
          // The server's top-level overlap statement prints
          // once, after the rows.
          if (m.medAnalysisOverlap.isNotEmpty) ...[
            _divider(pal),
            _body(pal, m.medAnalysisOverlap),
          ],
        ],
      ]));
    }

    // 11 — Patterns and avenues: finding cards.
    if (m.patterns != null) {
      final p = m.patterns!;
      out.add(_section(pal, patternsSectionTitle, [
        if (p.isUnavailable)
          _body(pal, patternsUnavailableLine)
        else ...[
          _body(pal, patternsIntroLine),
          if (p.findings.isEmpty)
            _body(pal, patternsEmptyLine)
          else
            for (var i = 0; i < p.findings.length; i++) ...[
              if (i > 0) _divider(pal),
              _body(pal, p.findings[i].label, bold: true),
              _body(pal, 'Evidence: ${p.findings[i].evidence}'),
              _body(pal, 'Avenue: ${p.findings[i].avenue}'),
            ],
        ],
      ]));
    }

    // 12 — Log data: finding cards.
    if (m.logData.isNotEmpty) {
      out.add(_section(pal, 'Log data', [
        for (var i = 0; i < m.logData.length; i++) ...[
          if (i > 0) _divider(pal),
          if (m.logData[i].label.isNotEmpty)
            _body(pal, m.logData[i].label, bold: true),
          if (m.logData[i].evidence.isNotEmpty)
            _body(pal, m.logData[i].evidence),
          if (m.logData[i].avenue.isNotEmpty)
            _body(pal, 'Avenue: ${m.logData[i].avenue}'),
        ],
      ]));
    }

    // 13 — Questions for the care team.
    final questions = m.renderedQuestions;
    if (questions.isNotEmpty) {
      out.add(_section(pal, 'Questions for the care team', [
        _muted(pal, weeklyV2QuestionsForLine),
        const SizedBox(height: 5),
        for (var i = 0; i < questions.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: _body(pal, '${i + 1}. ${questions[i]}'),
          ),
      ]));
    }

    // 14 — Appendix: Correlations.
    {
      final lines = <String>[];
      final ct = m.correlations['text'];
      if (ct is String && ct.isNotEmpty) lines.add(ct);
      final rawLines = m.correlations['lines'];
      if (rawLines is List) {
        for (final e in rawLines) {
          if (e is String && e.trim().isNotEmpty) lines.add(e.trim());
        }
      }
      if (lines.isNotEmpty) {
        out.add(_section(pal, 'Appendix: Correlations', [
          for (var i = 0; i < lines.length; i++) ...[
            if (i > 0) _divider(pal),
            _body(pal, lines[i]),
          ],
        ]));
      }
    }

    // 15 — Data availability and source freshness.
    if (m.dataAvailability.isNotEmpty) {
      out.add(_section(pal, 'Data availability and source freshness', [
        for (var i = 0; i < m.dataAvailability.length; i++) ...[
          if (i > 0) _divider(pal),
          _body(pal, m.dataAvailability[i].line),
        ],
      ]));
    }

    // 16 — Disclaimer: printed exactly once, inside the Verdict
    // block (Ruling 1.4 — Juno F1); no standalone section here.

    return out;
  }

  Widget _trendChip(DesignedReportPalette pal, String trend) {
    final color = trend == 'Better'
        ? pal.better
        : trend == 'Worse'
            ? pal.worse
            : pal.same;
    final icon = trend == 'Better'
        ? Icons.arrow_upward
        : trend == 'Worse'
            ? Icons.arrow_downward
            : Icons.remove;
    return Row(children: [
      Icon(icon, size: 13, color: color),
      const SizedBox(width: 3),
      Flexible(
        child: Text(trend,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w700)),
      ),
    ]);
  }

  List<Widget> _gridSections(DesignedReportPalette pal) {
    final m = metrics;
    final out = <Widget>[];
    const chunkSize = 8;

    Widget gridTable(List<String> colHeaders, List<String> colYears,
        List<(String, List<String>)> rows) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const FixedColumnWidth(64),
          columnWidths: const {0: FixedColumnWidth(130)},
          children: [
            TableRow(children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('Metric',
                    style: TextStyle(
                        color: pal.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w800)),
              ),
              for (var i = 0; i < colHeaders.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(children: [
                    Text(colHeaders[i],
                        style: TextStyle(
                            color: pal.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w800)),
                    if (colYears[i].isNotEmpty)
                      Text(colYears[i],
                          style: TextStyle(
                              color: pal.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w800)),
                  ]),
                ),
            ]),
            for (final (label, cells) in rows)
              TableRow(
                decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: pal.hairline, width: 0.5))),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Text(label,
                        style: TextStyle(
                            color: pal.text,
                            fontSize: 12,
                            fontWeight: FontWeight.w700)),
                  ),
                  for (final c in cells)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(c,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pal.text, fontSize: 12)),
                    ),
                ],
              ),
          ],
        ),
      );
    }

    if (m.gridRollupBuckets.isNotEmpty) {
      final buckets = m.gridRollupBuckets;
      for (var c0 = 0; c0 < buckets.length; c0 += chunkSize) {
        final chunk = buckets.skip(c0).take(chunkSize).toList();
        out.add(_section(
          pal,
          c0 == 0
              ? m.designedGridTitle
              : '${m.designedGridTitle} (continued)',
          [
            gridTable(
              [for (final b in chunk) b.header],
              [
                for (final b in chunk)
                  (DateTime.tryParse(b.start)?.year ?? '').toString(),
              ],
              [
                for (final (key, label) in weeklyRollupGridRows)
                  (label, [for (final b in chunk) b.cellText(key)]),
              ],
            ),
            if (c0 == 0) ...[
              const SizedBox(height: 6),
              _muted(
                  pal,
                  m.gridRollupLegend ??
                      '- means nothing was logged for that period. '
                          'n/a means the value is not in the source data.'),
              if (m.gridRollupCoverageNote != null)
                _muted(pal, m.gridRollupCoverageNote!),
            ],
          ],
        ));
      }
    } else if (m.grid.isNotEmpty) {
      final days = m.grid;
      for (var c0 = 0; c0 < days.length; c0 += chunkSize) {
        final chunk = days.skip(c0).take(chunkSize).toList();
        out.add(_section(
          pal,
          c0 == 0 ? m.designedGridTitle : '${m.designedGridTitle} (continued)',
          [
            gridTable(
              [for (final d in chunk) shortDateLabel(d.date)],
              [
                for (final d in chunk)
                  (DateTime.tryParse(d.date)?.year ?? '').toString(),
              ],
              [
                for (final (key, label) in weeklyV2GridRows)
                  (
                    label,
                    [
                      for (final d in chunk)
                        gridCellText(key,
                            d.cells[key] ?? const ComputedGridCell()),
                    ],
                  ),
              ],
            ),
            if (c0 == 0) ...[
              const SizedBox(height: 6),
              _muted(pal, weeklyV2GridLegend),
            ],
          ],
        ));
      }
    }
    return out;
  }

  Future<void> _openFocusCorrection(
      BuildContext context, DesignedReportPalette pal) async {
    final m = metrics;
    // Candidate labels: the focus labels the report used, plus
    // the scorecard's metric labels (the metrics a focus can
    // name). Copy Juno-ruled Dec 1, 2026 (approved as drafted).
    final candidates = <String>{
      ...m.focus.labels,
      for (final r in m.scorecard) r.label,
    }.toList();
    final selected = {...m.focus.labels};
    final saved = await showModalBottomSheet<List<String>>(
      context: context,
      backgroundColor: pal.card,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Change focus',
                    style: TextStyle(
                        color: pal.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Text(
                    'Pick what the report should focus on. Your choice '
                    'is saved and used for later reports.',
                    style: TextStyle(color: pal.muted, fontSize: 13)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final label in candidates)
                      ChoiceChip(
                        label: Text(label),
                        selected: selected.contains(label),
                        onSelected: (on) => setSheetState(() {
                          if (on) {
                            selected.add(label);
                          } else {
                            selected.remove(label);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    key: const Key('report_focus_save'),
                    onPressed: selected.isEmpty
                        ? null
                        : () => Navigator.of(sheetContext)
                            .pop(selected.toList()),
                    child: const Text('Save focus'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (saved != null && saved.isNotEmpty) {
      await onFocusCorrection?.call(saved);
    }
  }
}

/// The designed report as its own page (the navigation target
/// that replaces the retired plain-text mirror page).
class DesignedReportPage extends StatelessWidget {
  final ComputedMetrics metrics;
  final Future<void> Function(List<String> labels)? onFocusCorrection;
  const DesignedReportPage({
    super.key,
    required this.metrics,
    this.onFocusCorrection,
  });

  @override
  Widget build(BuildContext context) {
    final pal = DesignedReportPalette.of(Theme.of(context).brightness);
    return Scaffold(
      backgroundColor: pal.page,
      appBar: AppBar(
        backgroundColor: pal.page,
        title: Text(metrics.snapshotTitle,
            style: TextStyle(color: pal.text, fontSize: 15)),
      ),
      body: DesignedReportView(
        metrics: metrics,
        onFocusCorrection: onFocusCorrection,
      ),
    );
  }
}

/// Drawn chart for the in-app view (Flutter CustomPainter):
/// line series with the his-usual dashed reference, null gaps
/// broken; bars for spike count; sparse paired points for blood
/// pressure. Mirrors the PDF chart's rules.
class _ReportChartPainter extends CustomPainter {
  final ComputedChartSeries series;
  final DesignedReportPalette pal;
  const _ReportChartPainter(this.series, this.pal);

  @override
  void paint(Canvas canvas, Size size) {
    const left = 30.0;
    const right = 6.0;
    const top = 6.0;
    const bottom = 16.0;
    final w = size.width - left - right;
    final h = size.height - top - bottom;
    final values = <double>[
      for (final p in series.points)
        if (p.value != null) p.value!,
      for (final p in series.points) ...[
        if (p.systolic != null) p.systolic!,
        if (p.diastolic != null) p.diastolic!,
      ],
      if (series.normalRef != null) series.normalRef!,
    ];
    if (values.isEmpty) return;
    var minV = values.reduce((a, b) => a < b ? a : b);
    var maxV = values.reduce((a, b) => a > b ? a : b);
    if (series.isBars) minV = 0;
    if (maxV == minV) {
      maxV = minV + 1;
    } else {
      final pad = (maxV - minV) * 0.08;
      minV -= pad;
      maxV += pad;
    }
    double xFor(int i) => left +
        (series.points.length <= 1
            ? w / 2
            : w * i / (series.points.length - 1));
    double yFor(double v) => top + h * (1 - (v - minV) / (maxV - minV));

    final axis = Paint()
      ..color = pal.hairline
      ..strokeWidth = 0.7;
    canvas.drawLine(
        Offset(left, top), Offset(left, top + h), axis);
    canvas.drawLine(
        Offset(left, top + h), Offset(left + w, top + h), axis);

    void label(String t, Offset o) {
      final tp = TextPainter(
        text: TextSpan(
            text: t, style: TextStyle(color: pal.muted, fontSize: 9)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, o);
    }

    label(series.formatValue(maxV), Offset(0, top));
    label(series.formatValue(minV), Offset(0, top + h - 10));
    final n = series.points.length;
    final step = n <= 6 ? 1 : (n / 6).ceil();
    for (var i = 0; i < n; i += step) {
      final d = series.points[i].date;
      if (d.length >= 10) {
        label(d.substring(5), Offset(xFor(i) - 8, top + h + 3));
      }
    }

    if (series.normalRef != null && !series.isBars) {
      final dash = Paint()
        ..color = pal.muted
        ..strokeWidth = 0.8;
      final y = yFor(series.normalRef!);
      for (var x = left; x < left + w; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(x + 4, y), dash);
      }
    }

    void plotLine(double? Function(ComputedChartPoint) pick, Color color) {
      final line = Paint()
        ..color = color
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;
      final path = Path();
      var pen = false;
      for (var i = 0; i < n; i++) {
        final v = pick(series.points[i]);
        if (v == null) {
          pen = false;
          continue;
        }
        final o = Offset(xFor(i), yFor(v));
        if (!pen) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
        pen = true;
      }
      canvas.drawPath(path, line);
      final dot = Paint()..color = color;
      for (var i = 0; i < n; i++) {
        final v = pick(series.points[i]);
        if (v == null) continue;
        canvas.drawCircle(Offset(xFor(i), yFor(v)), 1.8, dot);
      }
    }

    if (series.isBars) {
      final bar = Paint()..color = pal.accent;
      final bw = (w / n) * 0.62;
      for (var i = 0; i < n; i++) {
        final v = series.points[i].value;
        if (v == null) continue;
        canvas.drawRect(
          Rect.fromLTRB(
              xFor(i) - bw / 2, yFor(v), xFor(i) + bw / 2, top + h),
          bar,
        );
      }
    } else if (series.isBloodPressure) {
      plotLine((p) => p.systolic, pal.accent);
      plotLine((p) => p.diastolic, pal.muted);
    } else {
      plotLine((p) => p.value, pal.accent);
    }
  }

  @override
  bool shouldRepaint(_ReportChartPainter old) =>
      old.series != series || old.pal != pal;
}
