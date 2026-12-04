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

/// The designed view's palette for one brightness
/// (FURNITURE-SPEC palettes, mirroring the PDF palette).
class DesignedReportPalette {
  final Color page;
  final Color card;
  final Color border;
  final Color accent;
  final Color text;
  final Color muted;
  final Color hairline;
  final Color headerBand;
  final Color headerText;
  final Color gridLine;
  final Color better;
  final Color worse;
  final Color same;
  final Color betterBg;
  final Color worseBg;
  final Color sameBg;
  const DesignedReportPalette({
    required this.page,
    required this.card,
    required this.border,
    required this.accent,
    required this.text,
    required this.muted,
    required this.hairline,
    required this.headerBand,
    required this.headerText,
    required this.gridLine,
    required this.better,
    required this.worse,
    required this.same,
    required this.betterBg,
    required this.worseBg,
    required this.sameBg,
  });

  factory DesignedReportPalette.of(Brightness brightness) =>
      brightness == Brightness.light
          ? const DesignedReportPalette(
              page: Color(0xFFFFFFFF),
              card: Color(0xFFFFFFFF),
              border: Color(0xFFD9E1EA),
              accent: Color(0xFF0B5FA5),
              text: Color(0xFF1A1D21),
              muted: Color(0xFF5B6672),
              hairline: Color(0xFFD9E1EA),
              headerBand: Color(0xFFEAF1F9),
              headerText: Color(0xFF0B5FA5),
              gridLine: Color(0xFFE6EBF2),
              better: Color(0xFF1E7B34),
              worse: Color(0xFFB3261E),
              same: Color(0xFF5B6672),
              betterBg: Color(0xFFE2F3E5),
              worseBg: Color(0xFFFBE7E7),
              sameBg: Color(0xFFEDF0F4),
            )
          : const DesignedReportPalette(
              page: Color(0xFF080E1A),
              card: Color(0xFF101623),
              border: Color(0xFF2E2F60),
              accent: Color(0xFF9D94FF),
              text: Color(0xFFCED3E0),
              muted: Color(0xFF9498AC),
              hairline: Color(0xFF2A3350),
              headerBand: Color(0xFF1A2138),
              headerText: Color(0xFFC9C2FF),
              gridLine: Color(0xFF232B45),
              better: Color(0xFF4CC38A),
              worse: Color(0xFFFF9D94),
              same: Color(0xFF9A9AA3),
              betterBg: Color(0xFF16322E),
              worseBg: Color(0xFF351D28),
              sameBg: Color(0xFF1A2138),
            );

  /// The trend pill's (fill, text) pair for one trend word.
  (Color, Color) pillColors(String trend) => switch (trend) {
        'Better' => (betterBg, better),
        'Worse' => (worseBg, worse),
        _ => (sameBg, same),
      };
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
        // Title block (spec): TABS eyebrow, the unprefixed
        // snapshot title, the Prepared-for subtitle. (The PDF's
        // right-aligned Generated date has no in-app source —
        // the view carries no generation timestamp.)
        Text('TABS',
            style: TextStyle(
                color: pal.accent,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.5)),
        const SizedBox(height: 6),
        Text(m.snapshotTitle,
            style: TextStyle(
                color: pal.text, fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 3),
        Text('Tyson Scadden · Prepared for Brad Richards',
            style: TextStyle(color: pal.muted, fontSize: 13)),
        const SizedBox(height: 16),
        ..._sections(context, pal),
      ],
    );
  }

  Widget _section(
      DesignedReportPalette pal, String title, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.only(bottom: 13.5),
      padding: const EdgeInsets.fromLTRB(15, 13.5, 15, 13.5),
      decoration: BoxDecoration(
        color: pal.card,
        border: Border.all(color: pal.border, width: 0.75),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title.toUpperCase(),
              style: TextStyle(
                  color: pal.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2)),
          const SizedBox(height: 9),
          ...children,
        ],
      ),
    );
  }

  /// Trend pill badge (spec §4): rounded-full fill, a small
  /// triangle glyph for Better/Worse, bold word.
  Widget _pill(DesignedReportPalette pal, String trend) {
    final (bg, fg) = pal.pillColors(trend);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trend == 'Better' || trend == 'Worse') ...[
            Icon(
              trend == 'Better'
                  ? Icons.arrow_drop_up
                  : Icons.arrow_drop_down,
              size: 15,
              color: fg,
            ),
          ],
          Text(trend,
              style: TextStyle(
                  color: fg, fontSize: 11.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  /// One bulleted line: drawn dot + wrapped text.
  Widget _bullet(DesignedReportPalette pal, String text) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 4,
              height: 4,
              decoration:
                  BoxDecoration(shape: BoxShape.circle, color: pal.text),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(child: _body(pal, text)),
        ],
      );

  /// Small-caps gray column head (Patient summary, spec §1).
  Widget _colHead(DesignedReportPalette pal, String text) => Text(
        text,
        style: TextStyle(
            color: pal.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.75),
      );

  /// Shaded-band table header text (spec §4).
  Widget _bandHead(DesignedReportPalette pal, String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Text(text,
            style: TextStyle(
                color: pal.headerText,
                fontSize: 11,
                fontWeight: FontWeight.w800)),
      );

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

    // 1 — Patient summary: focus line first (founder-directed,
    // stays, with its correction affordance), then THREE
    // columns — CONDITIONS / CURRENT MEDICATIONS / KEY FACTS
    // (spec §1); the columns stack on narrow widths.
    if (m.patientSummaryFacts.isNotEmpty ||
        m.currentMedications.isNotEmpty ||
        m.focus.isPresent) {
      // C5/R2: CONDITIONS empty form is the server's
      // `None listed`; other columns keep the dash.
      Widget summaryColumn(String head, List<String> lines,
              {String emptyText = '—'}) =>
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _colHead(pal, head),
              const SizedBox(height: 3),
              if (lines.isEmpty)
                _body(pal, emptyText)
              else
                for (final line in lines) _body(pal, line),
            ],
          );
      final conditions = summaryColumn('CONDITIONS', [
        if (m.conditionsText.isNotEmpty) m.conditionsText,
      ], emptyText: 'None listed');
      final meds = summaryColumn('CURRENT MEDICATIONS', [
        for (final med in m.currentMedications) med.designedLine,
      ]);
      final facts = summaryColumn('KEY FACTS', m.keyFactLines);
      out.add(_section(pal, 'Patient summary', [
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
          const SizedBox(height: 8),
        ],
        LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                conditions,
                const SizedBox(height: 10),
                meds,
                const SizedBox(height: 10),
                facts,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: conditions),
              const SizedBox(width: 14),
              Expanded(child: meds),
              const SizedBox(width: 14),
              Expanded(child: facts),
            ],
          );
        }),
      ]));
    }

    // 2 — Verdict: bold lead + ONE flowing narrative paragraph
    // (supporting + tally). NO disclaimer here — it is the
    // report's closing line (added after the last section).
    out.add(_section(pal, 'Verdict', [
      Text(m.headline,
          style: TextStyle(
              color: pal.text, fontSize: 16, fontWeight: FontWeight.w800)),
      const SizedBox(height: 5),
      _body(
          pal,
          m.supportingPassage.isNotEmpty
              ? '${m.supportingPassage} ${m.tallySentence}'
              : m.tallySentence),
    ]));

    // 3 — Improvements and areas of concern: two side-by-side
    // bulleted columns (stacked on narrow widths).
    final imp = designedImprovements(m);
    if (!imp.isEmpty) {
      Widget impColumn(String head, List<String> lines) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _body(pal, head, bold: true),
              const SizedBox(height: 4),
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: _bullet(pal, line),
                ),
              if (lines.isEmpty) _muted(pal, 'Nothing stood out.'),
            ],
          );
      out.add(_section(pal, 'Improvements and areas of concern', [
        LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                impColumn('Improvements', imp.better),
                const SizedBox(height: 10),
                impColumn('Areas of concern', imp.worse),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: impColumn('Improvements', imp.better)),
              const SizedBox(width: 16),
              Expanded(child: impColumn('Areas of concern', imp.worse)),
            ],
          );
        }),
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
            TableRow(
              decoration: BoxDecoration(
                color: pal.headerBand,
                borderRadius: BorderRadius.circular(6),
              ),
              children: [
                for (final h in [
                  'METRIC',
                  m.periodColumnHeader.toUpperCase(),
                  m.priorColumnHeader.toUpperCase(),
                  'HIS NORMAL',
                  'TREND',
                ])
                  _bandHead(pal, h),
              ],
            ),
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
                      child: Text(row.label,
                          style: TextStyle(
                              color: pal.text,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700)),
                    ),
                    for (final cell in [
                      // Spec §4: plain values in cells (server
                      // cleanCellDisplay parity).
                      cleanCellDisplay(row, row.period, isNormal: false),
                      cleanCellDisplay(row, row.prior, isNormal: false),
                      cleanCellDisplay(row, row.displayNormal,
                          isNormal: true),
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(cell,
                            style: TextStyle(color: pal.text, fontSize: 12.5)),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _pill(pal, row.trend),
                      ),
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

    // 5 — Long-term trends: shaded header band + pill
    // directions (spec §5).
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
            TableRow(
              decoration: BoxDecoration(
                color: pal.headerBand,
                borderRadius: BorderRadius.circular(6),
              ),
              children: [
                for (final h in [
                  'METRIC',
                  m.longTermEarlierLabel.toUpperCase(),
                  m.longTermRecentLabel.toUpperCase(),
                  'DIRECTION',
                ])
                  _bandHead(pal, h),
              ],
            ),
            for (final r in m.longTermTrends)
              TableRow(
                decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: pal.hairline, width: 0.5))),
                children: [
                  for (final v in [r.metric, r.earlier, r.recent])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(v,
                          style: TextStyle(
                              color: pal.text,
                              fontSize: 12.5,
                              fontWeight: v == r.metric
                                  ? FontWeight.w700
                                  : FontWeight.normal)),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _pill(pal, r.direction),
                    ),
                  ),
                ],
              ),
          ],
        ),
        // C3/R3: the in-card footnote, verbatim, as the server
        // PDF and the app PDF print it.
        const SizedBox(height: 6),
        Text(weeklyV2LongTermNote,
            style: TextStyle(
                color: pal.muted,
                fontSize: 12,
                fontStyle: FontStyle.italic,
                height: 1.4)),
      ]));
    }

    // 6 — Charts: small multiples inside two Charts cards
    // (spec §6), mirroring the PDF: card 1 Daily Score /
    // Minutes over 100 / HR spikes / Resting heart rate; card 2
    // HRV / Sleep / Peak heart rate / combined Blood pressure /
    // Calories. Two columns on wide surfaces, one on phones.
    {
      final display = m.designedChartSeries;
      const card1Keys = [
        'dailyScore',
        'minutesOver100',
        'spikeCount',
        'restingHr',
      ];
      final card1 = [
        for (final s in display)
          if (card1Keys.contains(s.key)) s,
      ];
      final card2 = [
        for (final s in display)
          if (!card1Keys.contains(s.key)) s,
      ];
      Widget chartCell(ComputedChartSeries srs) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(srs.title.toUpperCase(),
                  style: TextStyle(
                      color: pal.muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.9)),
              // R5: the server's chart note verbatim (usual
              // with unit, or the fixed sub-note).
              if (srs.chartNote.isNotEmpty) _muted(pal, srs.chartNote),
              const SizedBox(height: 3),
              SizedBox(
                height: 95,
                child: CustomPaint(
                  painter: _ReportChartPainter(srs, pal),
                  size: const Size(double.infinity, 95),
                ),
              ),
            ],
          );
      Widget multiples(List<ComputedChartSeries> list) =>
          LayoutBuilder(builder: (context, constraints) {
            if (constraints.maxWidth < 560) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < list.length; i++) ...[
                    if (i > 0) const SizedBox(height: 12),
                    chartCell(list[i]),
                  ],
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < list.length; i += 2) ...[
                  if (i > 0) const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: chartCell(list[i])),
                      const SizedBox(width: 17),
                      Expanded(
                          child: i + 1 < list.length
                              ? chartCell(list[i + 1])
                              : const SizedBox()),
                    ],
                  ),
                ],
              ],
            );
          });
      if (card1.isNotEmpty) {
        out.add(_section(pal, 'Charts', [multiples(card1)]));
      }
      if (card2.isNotEmpty) {
        out.add(_section(
            pal, card1.isNotEmpty ? 'Charts, continued' : 'Charts', [
          multiples(card2)
        ]));
      }
    }

    // 7 — Grid.
    out.addAll(_gridSections(pal));

    // 8 — Notable days: two-column entries (mock p4) — bold
    // date with `Score NN` at the right, stats as one wrapped
    // prose line beneath; stacked on narrow widths.
    if (m.notableDays.isNotEmpty) {
      Widget notableEntry(ComputedNotableDay d) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _body(pal, shortDateLabel(d.date), bold: true),
                  const Spacer(),
                  if (d.scoreText != null)
                    _body(pal, d.scoreText!, bold: true),
                ],
              ),
              const SizedBox(height: 2),
              _body(pal, d.statsProse),
            ],
          );
      out.add(_section(pal, 'Notable days', [
        LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < m.notableDays.length; i++) ...[
                  if (i > 0) _divider(pal),
                  notableEntry(m.notableDays[i]),
                ],
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < m.notableDays.length; i += 2) ...[
                if (i > 0) _divider(pal),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: notableEntry(m.notableDays[i])),
                    const SizedBox(width: 16),
                    Expanded(
                        child: i + 1 < m.notableDays.length
                            ? notableEntry(m.notableDays[i + 1])
                            : const SizedBox()),
                  ],
                ),
              ],
            ],
          );
        }),
      ]));
    }

    // 9 — What medication changed: a real grid.
    {
      final children = <Widget>[];
      if (m.medChangesInWindow.isEmpty) {
        // Statement form (spec §9): no-changes line + the prior
        // change under a bold `Most recent change:` lead.
        children.add(_body(pal, m.noChangesText));
        final recent = m.mostRecentChangeSummary;
        if (recent != null) {
          children.add(const SizedBox(height: 4));
          children.add(Text.rich(
            TextSpan(children: [
              TextSpan(
                text: 'Most recent change: ',
                style: TextStyle(
                    color: pal.text,
                    fontSize: 13.5,
                    height: 1.4,
                    fontWeight: FontWeight.w700),
              ),
              TextSpan(
                text: recent,
                style: TextStyle(color: pal.text, fontSize: 13.5, height: 1.4),
              ),
            ]),
          ));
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
            TableRow(
              decoration: BoxDecoration(
                color: pal.headerBand,
                borderRadius: BorderRadius.circular(6),
              ),
              children: [
                // C6: §9 Title Case header, matching the server.
                for (final h in ['Date', 'Change', 'Status'])
                  _bandHead(pal, h),
              ],
            ),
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

    // 10 — Medication and intervention analysis (mock p4):
    // one-line paren-form med list, bold `Name dose` subheads,
    // narrative paragraphs, overlap as the closing footnote.
    if (m.currentMedications.isNotEmpty || m.medAnalysis.isNotEmpty) {
      out.add(_section(pal, 'Medication and intervention analysis', [
        if (m.currentMedications.isNotEmpty)
          _body(pal,
              'Current medications: ${m.currentMedicationsAnalysisLine}'),
        if (m.medAnalysis.isNotEmpty) ...[
          if (m.currentMedications.isNotEmpty) _divider(pal),
          for (var i = 0; i < m.medAnalysis.length; i++) ...[
            if (i > 0) _divider(pal),
            // R4f: analysis subheads carry the spaced dose form.
            _body(pal, m.medAnalysis[i].analysisSubhead, bold: true),
            _body(pal, m.medAnalysis[i].narrativeParagraph),
            if (m.medAnalysis[i].overlap.isNotEmpty)
              Text(m.medAnalysis[i].overlap,
                  style: TextStyle(
                      color: pal.muted,
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      height: 1.4)),
          ],
          // The server's top-level overlap statement prints
          // once, after the rows, as the closing footnote.
          if (m.medAnalysisOverlap.isNotEmpty) ...[
            _divider(pal),
            Text(m.medAnalysisOverlap,
                style: TextStyle(
                    color: pal.muted,
                    fontSize: 12,
                    fontStyle: FontStyle.italic,
                    height: 1.4)),
          ],
        ],
      ]));
    }

    // 11 — Patterns and avenues (spec §11): bold title,
    // narrative paragraph, AVENUE pill at the START of the
    // avenue line. No intro line, no Evidence:/Avenue: labels.
    if (m.patterns != null) {
      final p = m.patterns!;
      out.add(_section(pal, patternsSectionTitle, [
        if (p.isUnavailable)
          _body(pal, patternsUnavailableLine)
        else if (p.findings.isEmpty)
          _body(pal, patternsEmptyLine)
        else
          for (var i = 0; i < p.findings.length; i++) ...[
            if (i > 0) _divider(pal),
            _body(pal, p.findings[i].label, bold: true),
            _body(pal, p.findings[i].evidence),
            const SizedBox(height: 3),
            Text.rich(
              TextSpan(children: [
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      border: Border.all(color: pal.accent, width: 0.8),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text('AVENUE',
                        style: TextStyle(
                            color: pal.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700)),
                  ),
                ),
                const TextSpan(text: '  '),
                TextSpan(
                  text: p.findings[i].avenue,
                  style: TextStyle(
                      color: pal.text, fontSize: 13.5, height: 1.4),
                ),
              ]),
            ),
          ],
      ]));
    }

    // 12 — Log data: narrative subsections (spec §12) — the
    // designed form composed by ComputedMetrics.designedLogData.
    if (m.logData.isNotEmpty) {
      final items = m.designedLogData;
      out.add(_section(pal, 'Log data', [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) _divider(pal),
          if (items[i].label.isNotEmpty)
            _body(pal, items[i].label, bold: true),
          if (items[i].evidence.isNotEmpty) _body(pal, items[i].evidence),
        ],
      ]));
    }

    // 13 — Questions for Brad (section name exactly, spec §13).
    final questions = m.renderedQuestions;
    if (questions.isNotEmpty) {
      out.add(_section(pal, 'Questions for Brad', [
        _muted(pal, weeklyV2QuestionsForLine),
        const SizedBox(height: 5),
        for (var i = 0; i < questions.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: _body(pal, '${i + 1}. ${questions[i]}'),
          ),
      ]));
    }

    // 14 — Appendix · Correlations (spec §14): scope line, bold
    // entry titles with stat lines in two columns on wide
    // surfaces, caveat as the closing footnote.
    {
      final entries = m.appendixEntries;
      if (entries.isNotEmpty) {
        out.add(_section(pal, 'Appendix · Correlations', [
          if (m.appendixScope.isNotEmpty) ...[
            _body(pal, m.appendixScope),
            _divider(pal),
          ],
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) _divider(pal),
            if (entries[i].title != null)
              _body(pal, entries[i].title!, bold: true),
            if (entries[i].stats.length >= 2)
              LayoutBuilder(builder: (context, constraints) {
                if (constraints.maxWidth < 560) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final s in entries[i].stats) _body(pal, s),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _body(pal, entries[i].stats[0])),
                    const SizedBox(width: 16),
                    Expanded(
                        child:
                            _body(pal, entries[i].stats.sublist(1).join(' '))),
                  ],
                );
              })
            else if (entries[i].stats.isNotEmpty)
              _body(pal, entries[i].stats.first),
          ],
          if (m.appendixCaveat.isNotEmpty) ...[
            _divider(pal),
            Text(m.appendixCaveat,
                style: TextStyle(
                    color: pal.muted,
                    fontSize: 12,
                    fontStyle: FontStyle.italic,
                    height: 1.4)),
          ],
        ]));
      }
    }

    // 15 — Data availability and source freshness: compact
    // humanized lines in columns (spec §15) — three on wide
    // surfaces, two on phones; raw source keys never print.
    if (m.dataAvailability.isNotEmpty) {
      final lines = [for (final e in m.dataAvailability) e.compactLine];
      out.add(_section(pal, 'Data availability and source freshness', [
        LayoutBuilder(builder: (context, constraints) {
          final cols = constraints.maxWidth >= 560 ? 3 : 2;
          final perCol = (lines.length / cols).ceil();
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var c = 0; c < cols; c++) ...[
                if (c > 0) const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final line in lines.skip(c * perCol).take(perCol))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(line,
                              style: TextStyle(
                                  color: pal.text, fontSize: 12, height: 1.4)),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          );
        }),
      ]));
    }

    // 16 — Disclaimer: printed exactly once, as the report's
    // closing line (the in-app form of the PDF's final-page
    // footer line) — never inside the Verdict card.
    out.add(Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Text(m.disclaimerText,
          style: TextStyle(
              color: pal.muted,
              fontSize: 12,
              fontStyle: FontStyle.italic,
              height: 1.4)),
    ));

    return out;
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
            TableRow(
              decoration: BoxDecoration(
                color: pal.headerBand,
                borderRadius: BorderRadius.circular(6),
              ),
              children: [
                _bandHead(pal, 'METRIC'),
                for (var i = 0; i < colHeaders.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(children: [
                      Text(colHeaders[i],
                          style: TextStyle(
                              color: pal.headerText,
                              fontSize: 11,
                              fontWeight: FontWeight.w800)),
                      if (colYears[i].isNotEmpty)
                        Text(colYears[i],
                            style: TextStyle(
                                color: pal.headerText,
                                fontSize: 11,
                                fontWeight: FontWeight.w800)),
                    ]),
                  ),
              ],
            ),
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
                      '— means nothing was logged for that period. '
                          'n/a means the value is not in the source data.'),
              if (m.gridRollupCoverageNote != null)
                _muted(pal, m.gridRollupCoverageNote!),
              _muted(pal, m.feelingGlossText),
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
    if (series.isBars || series.key == 'calories') minV = 0;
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

    // Hairline grid lines, then axes.
    final grid = Paint()
      ..color = pal.gridLine
      ..strokeWidth = 0.5;
    for (final f in [0.0, 0.25, 0.5, 0.75]) {
      canvas.drawLine(Offset(left, top + h * f),
          Offset(left + w, top + h * f), grid);
    }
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
        // Day numbers for ≤31-day ranges; MM-DD beyond.
        final text = n <= 31
            ? '${int.tryParse(d.substring(8, 10)) ?? d.substring(8, 10)}'
            : d.substring(5);
        label(text, Offset(xFor(i) - 8, top + h + 3));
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

    void plotLine(double? Function(ComputedChartPoint) pick, Color color,
        {bool dashed = false}) {
      final line = Paint()
        ..color = color
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;
      if (!dashed) {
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
      } else {
        // Dashed stroke: short segments along each leg.
        for (var i = 1; i < n; i++) {
          final a = pick(series.points[i - 1]);
          final b = pick(series.points[i]);
          if (a == null || b == null) continue;
          final p0 = Offset(xFor(i - 1), yFor(a));
          final p1 = Offset(xFor(i), yFor(b));
          final dist = (p1 - p0).distance;
          var t = 0.0;
          while (t < dist) {
            final t2 = (t + 4) > dist ? dist : t + 4;
            canvas.drawLine(
              Offset(p0.dx + (p1.dx - p0.dx) * t / dist,
                  p0.dy + (p1.dy - p0.dy) * t / dist),
              Offset(p0.dx + (p1.dx - p0.dx) * t2 / dist,
                  p0.dy + (p1.dy - p0.dy) * t2 / dist),
              line,
            );
            t += 7;
          }
        }
      }
      final dot = Paint()..color = color;
      for (var i = 0; i < n; i++) {
        final v = pick(series.points[i]);
        if (v == null) continue;
        canvas.drawCircle(Offset(xFor(i), yFor(v)), 1.8, dot);
      }
    }

    if (series.isBars || series.key == 'calories') {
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
      // Combined plot (spec §6): systolic solid accent,
      // diastolic dashed accent on the same axes.
      plotLine((p) => p.systolic, pal.accent);
      plotLine((p) => p.diastolic, pal.accent, dashed: true);
    } else {
      plotLine((p) => p.value, pal.accent);
    }
  }

  @override
  bool shouldRepaint(_ReportChartPainter old) =>
      old.series != series || old.pal != pal;
}
