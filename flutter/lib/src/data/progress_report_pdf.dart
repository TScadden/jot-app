import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:tabs_lab/src/data/report_asset_font_cache.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';

/// Round 66 — the pure-Dart port of native `util/ReportGenerator.kt`
/// (the snapshot `generateReport` path only; the separate graph-PDF
/// generator is a different native feature and is not ported here).
///
/// Geometry, byte-for-byte from native: A4 595×842pt, margin 45,
/// content width 505, title 22pt bold rgb(33,33,33), section headers
/// 16pt bold rgb(0,102,204) with a 60pt underline, body 11pt
/// rgb(66,66,66) (bold/italic black), meta 9pt gray, line height 18
/// in the summary flow, page break when y > 780 with the next page
/// starting at y = 50 (continuation lines at 60 inside formatted
/// lines, as native's drawFormattedLine does).
///
/// Clean-wording rule (native): the Data Availability section maps
/// every status to CLEAN clinical wording only. Raw exception or
/// transport text NEVER reaches the PDF. Unified Report (A1):
/// the raw-fallback banner and summary are retired entirely —
/// no code path in this file renders a data-only template.

// ── Markup parsing (native summary renderer) ──────────────────────

sealed class SummaryBlock {
  const SummaryBlock();
}

class SectionBlock extends SummaryBlock {
  final String text;
  const SectionBlock(this.text);
}

class BulletBlock extends SummaryBlock {
  final String text;
  const BulletBlock(this.text);
}

class TextBlock extends SummaryBlock {
  final String text;
  const TextBlock(this.text);
}

/// Splits a summary into render blocks exactly as native's line
/// loop does: a line CONTAINING `[SECTION]` is a section header
/// (markers, `*` and `#` stripped); a line containing `[BULLET]`
/// becomes a "• " bullet (`*`/`#` stripped, leading `-` removed);
/// every other line is body text with `#` stripped. (Native keeps
/// `*` on plain lines — only `#` is stripped there.)
List<SummaryBlock> parseSummaryBlocks(String summary) {
  final out = <SummaryBlock>[];
  for (final line in summary.split('\n')) {
    if (line.contains('[SECTION]')) {
      out.add(SectionBlock(line
          .replaceAll('[SECTION]', '')
          .replaceAll('[BOLD]', '')
          .replaceAll('*', '')
          .replaceAll('#', '')
          .trim()));
    } else if (line.contains('[BULLET]')) {
      var t = line
          .replaceAll('[BULLET]', '')
          .replaceAll('*', '')
          .replaceAll('#', '')
          .trim();
      if (t.startsWith('-')) t = t.substring(1).trim();
      out.add(BulletBlock(t));
    } else {
      out.add(TextBlock(line.replaceAll('#', '')));
    }
  }
  return out;
}

/// One inline run after `[BOLD]` / `[ITALIC]` toggle parsing
/// (native drawFormattedLine: markers toggle state, never render).
class InlineRun {
  final String text;
  final bool bold;
  final bool italic;
  const InlineRun(this.text, {this.bold = false, this.italic = false});
}

List<InlineRun> parseInlineRuns(String text) {
  final runs = <InlineRun>[];
  var bold = false;
  var italic = false;
  var rest = text;
  void emit(String s) {
    if (s.isNotEmpty) runs.add(InlineRun(s, bold: bold, italic: italic));
  }

  while (rest.isNotEmpty) {
    final b = rest.indexOf('[BOLD]');
    final i = rest.indexOf('[ITALIC]');
    if (b == -1 && i == -1) {
      emit(rest);
      break;
    }
    final next = (b == -1) ? i : (i == -1 ? b : (b < i ? b : i));
    emit(rest.substring(0, next));
    if (next == b) {
      bold = !bold;
      rest = rest.substring(next + '[BOLD]'.length);
    } else {
      italic = !italic;
      rest = rest.substring(next + '[ITALIC]'.length);
    }
  }
  return runs;
}

/// The effective summary text the legacy flow renders: the AI
/// summary when present, else the fixed unavailable line.
/// Unified Report (A1): the raw-fallback summary is retired —
/// no path renders a data-only template.
String effectiveSummaryText(
  ReportSnapshot s, {
  String? aiSummary,
  required bool isRawFallback,
}) {
  if (aiSummary != null && aiSummary.trim().isNotEmpty) return aiSummary;
  return 'Clinical summary unavailable. Analysis based on raw snapshot data.';
}

/// Clean clinical wording for one availability status (native map).
///
/// VC 100132 Wave 2.5 (Vera A-C1): Juno R9-1/R9-2 printed forms are
/// exact. The count slot uses [availabilityCountPhrase] — `(1
/// record)` at N = 1 — on both the success and stored-only lines,
/// and a genuine zero (noData) for Daily Score / Blood Pressure
/// prints the ruled section sentence instead of the generic
/// `No data recorded`, so the rendered list lines read exactly:
///   `Daily Score: Unavailable. No Daily Scores were recorded for this period.`
///   `BloodPressure: Unavailable. No manual Blood Pressure readings were recorded for this period.`
/// "Data could not be retrieved" remains ONLY on actual fetch
/// failure (the fallthrough arm below).
String availabilityStatusText(SectionMetadata meta) => switch (meta.status) {
      DataSourceStatus.success =>
        'Available ${availabilityCountPhrase(meta.recordCount)}',
      // Juno Phase 1 ruling (SIGN): stored-only line, verbatim —
      // the count slot mirrors the success line's form.
      DataSourceStatus.storedOnly =>
        'Available from stored history ${availabilityCountPhrase(meta.recordCount)}',
      DataSourceStatus.noData =>
        ruledNoDataSentence(meta.sectionKey) != null
            ? 'Unavailable. ${ruledNoDataSentence(meta.sectionKey)}'
            : 'No data recorded',
      DataSourceStatus.permissionDenied =>
        'Unavailable. Permission not granted.',
      // Juno Phase 1 ruling (SIGN): stale-grant line, verbatim.
      DataSourceStatus.stale =>
        'Unavailable. Permission shown as granted, but read blocked.',
      _ => 'Unavailable. Data could not be retrieved.',
    };

/// The PDF availability label: the section key with ONLY its first
/// character upper-cased (native `replaceFirstChar uppercase` —
/// `bloodPressure` → "BloodPressure", `hrv` → "Hrv").
/// Exception: `dailyScore` is ruled as "Daily Score" to match
/// clinicianHeadingDailyScore (the mechanical rule produces "DailyScore").
///
/// `bloodPressure` deliberately keeps the mechanical form here.
/// This legacy label feeds the legacy PDF availability list, which
/// the VC 100132 A-C3 contract binds byte-identically to the AI
/// payload's availability segment (buildDataAvailability derives
/// the same form from the key; report_accuracy_vc100132_test P3
/// pins the agreement). Juno's delta ruling D2 (Dec 1, 2026) —
/// display label "Blood pressure" — governs the DESIGNED surfaces:
/// the designed path's ComputedAvailabilityEntry mapping carries
/// it, as does the server PDF's availabilityPdfLabel; the server
/// payload string likewise keeps 'BloodPressure:'. An earlier F4
/// change special-cased this function to "Blood pressure" and
/// broke the A-C3 agreement at the merged head (+4896 −3, P3);
/// reverted by the package coordinator the same day.
String availabilityPdfLabel(String key) {
  if (key == 'dailyScore') return 'Daily Score';
  return key.isEmpty ? key : key[0].toUpperCase() + key.substring(1);
}

// ── Document rendering ────────────────────────────────────────────

const _margin = 45.0;
const _contentWidth = 505.0;
const _pageHeight = 842.0;
const _bottomLimit = 780.0;

PdfColor _rgb(int r, int g, int b) => PdfColor(r / 255, g / 255, b / 255);

final _titleStyle = pw.TextStyle(
  font: pw.Font.helveticaBold(),
  fontSize: 22,
  color: _rgb(33, 33, 33),
);
final _sectionStyle = pw.TextStyle(
  font: pw.Font.helveticaBold(),
  fontSize: 16,
  color: _rgb(0, 102, 204),
);
final _bodyStyle = pw.TextStyle(
  font: pw.Font.helvetica(),
  fontSize: 11,
  color: _rgb(66, 66, 66),
);
final _boldStyle = pw.TextStyle(
  font: pw.Font.helveticaBold(),
  fontSize: 11,
  color: _rgb(0, 0, 0),
);
final _italicStyle = pw.TextStyle(
  font: pw.Font.helveticaOblique(),
  fontSize: 11,
  color: _rgb(0, 0, 0),
);
final _metaStyle = pw.TextStyle(
  font: pw.Font.helvetica(),
  fontSize: 9,
  color: _rgb(128, 128, 128),
);
pw.TextSpan _spanFor(InlineRun run) => pw.TextSpan(
      // A mid-line "•" has no glyph in the core font; the Latin-1
      // middot renders instead (leading bullets are drawn dots).
      text: run.text.replaceAll('•', '·'),
      style: run.bold ? _boldStyle : (run.italic ? _italicStyle : _bodyStyle),
    );

/// A bullet line with a DRAWN dot (the core Helvetica has no "•"
/// glyph — it renders a notdef box). Native draws the "• " as text
/// in its system font; the layout (dot, gap, wrapped text) matches.
pw.Widget _dotRow(String text, {required double width}) {
  return pw.SizedBox(
    width: width,
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 5),
          child: pw.Container(
            width: 4,
            height: 4,
            decoration: pw.BoxDecoration(
                shape: pw.BoxShape.circle, color: _rgb(66, 66, 66)),
          ),
        ),
        pw.SizedBox(width: 6),
        pw.Expanded(
          child: pw.RichText(
              text: pw.TextSpan(children: [
            for (final r in parseInlineRuns(text)) _spanFor(r)
          ])),
        ),
      ],
    ),
  );
}

/// The meta line under the title rule (native
/// ReportGenerator.kt:296-305): "Report Range: 30-Day Audit" OR
/// "Full Audit (N Days)" — the day-count parenthetical belongs to
/// Full Audit only — then the generated stamp. Native's separator
/// is "•" (U+2022); the pdf package's core Helvetica has no glyph
/// for it (renders a notdef box), so the separator here is the
/// Latin-1 middot — visually identical at 9pt.
String reportMetaLine(ReportSnapshot snapshot) {
  // Weekly Report Package 1: the weekly Mon–Sun range is labeled
  // as what it is — never the standard ranges' labels (Juno §d
  // Flag 4) and never a weekday/"closed week" claim (§d Flag 2).
  final rangeLabel = snapshot.isWeekly
      ? 'Weekly'
      : (snapshot.last30Days ? '30-Day Audit' : 'Full Audit');
  // Native ReportGenerator renders the day-count parenthetical
  // UNCONDITIONALLY: "30-Day Audit (30 Days)" included.
  return 'Report Range: $rangeLabel (${snapshot.durationDays} Days) '
      '· Generated: ${formatPdfGenerated(snapshot.generationTimestampMs)}';
}

/// Builds the report PDF bytes. Mirrors native's page flow: summary
/// pages (Canvas-style manual pagination, since native draws with
/// absolute y and breaks at y > 780), then the Data Availability
/// section closing the LAST summary page (or a fresh one when
/// y > 720). Unified Report (A5): the legacy chart pages are
/// retired entirely — charts live in the v2 Charts section.
Future<List<int>> buildReportPdfBytes(
  ReportSnapshot snapshot, {
  String? aiSummary,
  required bool isRawFallback,

  /// Weekly Report Package 1: the ONE weekly line the PDF
  /// carries (Juno §c rows 1.18–1.20, chosen by the completeness
  /// evaluator in weekly_report.dart): the receipt sentence, the
  /// low-data framing, or the blocked completeness line. Rendered
  /// directly under the meta line. Null for standard reports and
  /// for complete weeks with no receipt.
  String? weeklyLine,

  /// Weekly Report v2 (SPEC §5.6 A2): when the server's
  /// computedMetrics object is present (here or on the snapshot),
  /// the PDF renders the v2 layout — the ruled snapshot title and
  /// the v2 sections from weekly_report_v2.dart, in ruled order —
  /// instead of the v1 narrative flow, and the legacy chart pages
  /// are replaced by the v2 Charts section's data lines (the
  /// server PDF remains the graphical-chart surface; SPEC §5.3).
  /// Every number printed comes from the object's display
  /// strings, so this PDF cannot disagree with the server PDF.
  ComputedMetrics? computedMetrics,

  /// Designed Report package: the generation-time PDF theme
  /// choice (Light default / Dark), saved by the caller from the
  /// user's preference (SettingsStore.reportPdfThemeKey). Only
  /// the designed (v2) renderer consumes it.
  ReportPdfThemeChoice pdfTheme = ReportPdfThemeChoice.light,
}) async {
  // Designed Report package: a computedMetrics object renders
  // through the DESIGNED renderer (progress_report_pdf.dart,
  // designedReportPdfV1) — real tables, drawn charts, one-box
  // sections, flowing header, both themes. The mirror-markup
  // text layout is retired from this surface.
  final v2arly = computedMetrics ?? snapshot.computedMetrics;
  if (v2arly != null) {
    return buildDesignedReportPdfBytes(
      v2arly,
      generatedAt: DateTime.fromMillisecondsSinceEpoch(
          snapshot.generationTimestampMs),
      theme: pdfTheme,
      weeklyLine: weeklyLine,
      availability: [
        for (final e in snapshot.sectionMetadata.entries)
          ComputedAvailabilityEntry(
            // Designed surface: the HUMANIZED label (raw keys
            // like DeepSleep never print); the legacy
            // availabilityPdfLabel keeps serving the legacy
            // flow's A-C3-pinned segment below.
            source: ComputedAvailabilityEntry.humanizedSourceLabel(e.key),
            status: availabilityStatusText(e.value),
          ),
      ],
    );
  }
  final doc = pw.Document();
  // The legacy narrative flow serves only pre-unification held
  // results (no computedMetrics object); v2 reports take the
  // designed branch above, and no raw template exists on either
  // path (A1).
  final blocks = parseSummaryBlocks(effectiveSummaryText(snapshot,
      aiSummary: aiSummary, isRawFallback: isRawFallback));

  // Manual flow layout over A4 pages. Native draws text by BASELINE
  // (title baseline at y=50, rule at 62, meta baseline at 82); the
  // positions here are widget TOPS chosen to land the same
  // baselines (title top 28, rule 62, meta top 73), and the flow
  // cursor y tracks tops from there.
  final pages = <List<pw.Widget>>[];
  var current = <pw.Widget>[];
  var y = 28.0;
  void newPage({double startY = 39}) {
    pages.add(current);
    current = <pw.Widget>[];
    y = startY;
  }

  void place(pw.Widget w, double height) {
    current.add(pw.Positioned(
      left: _margin,
      top: y,
      child: pw.SizedBox(width: _contentWidth, child: w),
    ));
    y += height;
  }

  // Header (page 1 only in native): the legacy title.
  place(pw.Text('Tabs Clinical Audit Report', style: _titleStyle), 34);
  current.add(pw.Positioned(
    left: _margin,
    top: y,
    child: pw.Container(
        width: _contentWidth,
        decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300, width: 1)))),
  ));
  y += 11;
  place(
    pw.Text(
      reportMetaLine(snapshot),
      style: _metaStyle,
    ),
    25,
  );

  if (weeklyLine != null) {
    place(pw.Text(weeklyLine, style: _bodyStyle), 22);
  }

  // Summary blocks with native wrapping heights: pdf's text layout
  // wraps at the same content width; each rendered line is 18pt
  // tall in native (drawFormattedLine step) / 20 for section lines.
  for (final block in blocks) {
    if (block is SectionBlock) {
      y += 12;
      final lines = _measureLines(block.text, _sectionStyle, _contentWidth);
      if (y > _bottomLimit) newPage();
      place(
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(block.text, style: _sectionStyle),
            pw.SizedBox(height: 2),
            pw.Container(width: 60, height: 2, color: _rgb(0, 102, 204)),
          ],
        ),
        lines * 20 + 16,
      );
    } else if (block is BulletBlock) {
      // Native checks the page break per wrapped LINE; a block
      // that cannot fit whole moves/splits at line granularity.
      for (final chunk in _fitChunks(block.text, _contentWidth - 25,
          () => _bottomLimit - y, () => _bottomLimit - 39)) {
        if (y > _bottomLimit) newPage();
        final lines = _measureLines(chunk, _bodyStyle, _contentWidth - 25);
        current.add(pw.Positioned(
          left: _margin + 15,
          top: y,
          child: _dotRow(chunk, width: _contentWidth - 15),
        ));
        y += lines * 18 + 6;
        if (y > _bottomLimit) newPage();
      }
    } else if (block is TextBlock) {
      if (block.text.trim().isEmpty) {
        y += 6;
        continue;
      }
      // Native renders model lines that start with "•" as plain
      // text at the margin; here the leading bullet is a drawn dot
      // (core-font glyph limit) with the text beside it.
      final isBulletLine = block.text.trimLeft().startsWith('•');
      final bodyText = isBulletLine
          ? block.text.trimLeft().substring(1).trimLeft()
          : block.text;
      final textWidth = isBulletLine ? _contentWidth - 10 : _contentWidth;
      for (final chunk in _fitChunks(bodyText, textWidth,
          () => _bottomLimit - y, () => _bottomLimit - 39)) {
        if (y > _bottomLimit) newPage();
        final lines = _measureLines(chunk, _bodyStyle, textWidth);
        if (isBulletLine) {
          current.add(pw.Positioned(
            left: _margin,
            top: y,
            child: _dotRow(chunk, width: _contentWidth),
          ));
        } else {
          place(
            pw.RichText(
                text: pw.TextSpan(children: [
              for (final r in parseInlineRuns(chunk)) _spanFor(r)
            ])),
            lines * 18 + 6,
          );
        }
        if (isBulletLine) y += lines * 18 + 6;
        if (y > _bottomLimit) newPage();
      }
    }
  }

  // Data Availability & Source Freshness.
  y += 20;
  if (y > 720) newPage();
  final availTop = y;
  place(pw.Text('Data Availability & Source Freshness', style: _sectionStyle),
      24);
  current.add(pw.Positioned(
    left: _margin,
    top: availTop + 22,
    child: pw.Container(
        width: _contentWidth,
        decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300, width: 1)))),
  ));
  y += 6;
  for (final e in snapshot.sectionMetadata.entries) {
    if (y > _bottomLimit) newPage();
    current.add(pw.Positioned(
      left: _margin + 10,
      top: y,
      child: _dotRow(
          '${availabilityPdfLabel(e.key)}: ${availabilityStatusText(e.value)}',
          width: _contentWidth - 10),
    ));
    y += 15;
  }
  pages.add(current);

  for (final pageWidgets in pages) {
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat(595, _pageHeight),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Stack(children: pageWidgets),
    ));
  }

  return doc.save();
}

/// Splits [text] into word-boundary chunks whose estimated height
/// fits the space the caller reports: the first chunk gets
/// [firstHeight] points, later chunks [laterHeight]. Inline toggle
/// state restarts per chunk (native resets per raw line too; a
/// chunk boundary can only occur inside a very long single line).
List<String> _fitChunks(
  String text,
  double width,
  double Function() firstHeight,
  double Function() laterHeight,
) {
  int capacity(double heightPx) {
    final c = (heightPx / 18).floor();
    return c < 1 ? 1 : c;
  }

  if (_measureLines(text, _bodyStyle, width) <= capacity(firstHeight())) {
    return [text];
  }
  final chunks = <String>[];
  var rest = text;
  var first = true;
  while (rest.isNotEmpty) {
    final cap = capacity(first ? firstHeight() : laterHeight());
    if (_measureLines(rest, _bodyStyle, width) <= cap) {
      chunks.add(rest);
      break;
    }
    final words = rest.split(' ');
    var take = 0;
    var candidate = '';
    for (var i = 0; i < words.length; i++) {
      final next = candidate.isEmpty ? words[i] : '$candidate ${words[i]}';
      if (_measureLines(next, _bodyStyle, width) > cap && candidate.isNotEmpty) {
        break;
      }
      candidate = next;
      take = i + 1;
    }
    if (candidate.isEmpty) candidate = words.first;
    chunks.add(candidate);
    rest = words.skip(take == 0 ? 1 : take).join(' ');
    first = false;
  }
  return chunks;
}

/// Approximate line count for [text] at [width] under [style], using
/// the same greedy word wrap native's wrapText performs (character
/// widths from the real PDF font metrics via pw's text painter is
/// not exposed synchronously; Helvetica average-width estimation is
/// used only to decide page breaks, never rendered geometry).
int _measureLines(String text, pw.TextStyle style, double width) {
  final fontSize = style.fontSize ?? 11;
  // Helvetica average glyph width ≈ 0.52 × font size for mixed case.
  final charWidth = fontSize * 0.52;
  final maxChars = (width / charWidth).floor().clamp(1, 10000);
  var lines = 0;
  var currentLen = 0;
  for (final word in text.split(' ')) {
    final wlen = word.length;
    if (currentLen == 0) {
      currentLen = wlen;
    } else if (currentLen + 1 + wlen <= maxChars) {
      currentLen += 1 + wlen;
    } else {
      lines++;
      currentLen = wlen;
    }
    while (currentLen > maxChars) {
      lines++;
      currentLen -= maxChars;
    }
  }
  if (currentLen > 0 || lines == 0) lines++;
  return lines;
}

// ── Designed report renderer (Designed Report package) ──────────
//
// Renders computedMetrics DIRECTLY (never the mirror markup):
// real scorecard table, drawn charts, real grids, finding cards,
// the 16-section topical order of ACCEPTANCE, the ONE-BOX rule
// (outer section box only, hairline dividers, no inner boxes),
// a header that FLOWS (title, rule, and Generated line stack in
// a Column — no fixed-Y offsets, so a title of any length wraps
// without overlapping), and two generation-time themes.

/// Marker string for the ship gate: the built AAB's libapp.so is
/// grepped for this literal to prove the designed renderer is in
/// the shipped binary.
const String designedReportPdfV1 = 'designedReportPdfV1';

/// The generation-time PDF theme choice (saved preference;
/// Light is the default).
enum ReportPdfThemeChoice {
  light,
  dark;

  static ReportPdfThemeChoice fromSaved(String? v) =>
      v == 'dark' ? ReportPdfThemeChoice.dark : ReportPdfThemeChoice.light;

  String get savedValue => this == ReportPdfThemeChoice.dark ? 'dark' : 'light';
}

/// The designed renderer's palette (FURNITURE-SPEC palettes):
/// Light = white page, #0B5FA5 accents; Dark = #080E1A page,
/// #101623 filled cards, #9D94FF accents. Pill badge colors are
/// the spec's trend pairs (fill + text per theme).
class ReportPdfPalette {
  final PdfColor page;
  final PdfColor card;
  final PdfColor border;
  final PdfColor accent;
  final PdfColor title;
  final PdfColor text;
  final PdfColor muted;
  final PdfColor hairline;
  final PdfColor headerBand;
  final PdfColor headerText;
  final PdfColor gridLine;
  final PdfColor better;
  final PdfColor worse;
  final PdfColor same;
  final PdfColor betterBg;
  final PdfColor worseBg;
  final PdfColor sameBg;
  const ReportPdfPalette({
    required this.page,
    required this.card,
    required this.border,
    required this.accent,
    required this.title,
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

  factory ReportPdfPalette.of(ReportPdfThemeChoice theme) =>
      theme == ReportPdfThemeChoice.dark
          ? ReportPdfPalette(
              page: PdfColor.fromHex('#080E1A'),
              card: PdfColor.fromHex('#101623'),
              border: PdfColor.fromHex('#2E2F60'),
              accent: PdfColor.fromHex('#9D94FF'),
              title: PdfColor.fromHex('#EEF0F8'),
              text: PdfColor.fromHex('#CED3E0'),
              muted: PdfColor.fromHex('#9498AC'),
              hairline: PdfColor.fromHex('#2A3350'),
              headerBand: PdfColor.fromHex('#1A2138'),
              headerText: PdfColor.fromHex('#C9C2FF'),
              gridLine: PdfColor.fromHex('#232B45'),
              better: PdfColor.fromHex('#4CC38A'),
              worse: PdfColor.fromHex('#FF9D94'),
              same: PdfColor.fromHex('#9A9AA3'),
              betterBg: PdfColor.fromHex('#16322E'),
              worseBg: PdfColor.fromHex('#351D28'),
              sameBg: PdfColor.fromHex('#1A2138'),
            )
          : ReportPdfPalette(
              page: PdfColor.fromHex('#FFFFFF'),
              card: PdfColor.fromHex('#FFFFFF'),
              border: PdfColor.fromHex('#D9E1EA'),
              accent: PdfColor.fromHex('#0B5FA5'),
              title: PdfColor.fromHex('#1A1D21'),
              text: PdfColor.fromHex('#1A1D21'),
              muted: PdfColor.fromHex('#5B6672'),
              hairline: PdfColor.fromHex('#D9E1EA'),
              headerBand: PdfColor.fromHex('#EAF1F9'),
              headerText: PdfColor.fromHex('#0B5FA5'),
              gridLine: PdfColor.fromHex('#E6EBF2'),
              better: PdfColor.fromHex('#1E7B34'),
              worse: PdfColor.fromHex('#B3261E'),
              same: PdfColor.fromHex('#5B6672'),
              betterBg: PdfColor.fromHex('#E2F3E5'),
              worseBg: PdfColor.fromHex('#FBE7E7'),
              sameBg: PdfColor.fromHex('#EDF0F4'),
            );

  /// The trend pill's (fill, text) pair for one trend word.
  (PdfColor, PdfColor) pillColors(String trend) => switch (trend) {
        'Better' => (betterBg, better),
        'Worse' => (worseBg, worse),
        _ => (sameBg, same),
      };
}

/// The designed sections' titles in the ruled 16-section topical
/// order (sections with no supporting data drop out at render).
List<String> designedReportSectionTitles(
  ComputedMetrics m, {
  List<ComputedAvailabilityEntry> availability = const [],
}) {
  final titles = <String>[];
  if (m.patientSummaryFacts.isNotEmpty ||
      m.currentMedications.isNotEmpty ||
      m.focus.isPresent) {
    titles.add('Patient summary');
  }
  titles.add('Verdict');
  if (!designedImprovements(m).isEmpty) {
    titles.add('Improvements and areas of concern');
  }
  if (m.scorecard.isNotEmpty) titles.add('Scorecard');
  if (m.longTermTrends.isNotEmpty) titles.add('Long-term trends');
  if (m.chartSeriesList.isNotEmpty) titles.add('Charts');
  if (m.grid.isNotEmpty || m.gridRollupBuckets.isNotEmpty) {
    titles.add(m.designedGridTitle);
  }
  if (m.notableDays.isNotEmpty) titles.add('Notable days');
  titles.add(m.changedSectionTitle);
  if (m.currentMedications.isNotEmpty || m.medAnalysis.isNotEmpty) {
    titles.add('Medication and intervention analysis');
  }
  // Medication history: the block's own title (Juno C6 — the
  // strings live on the block, never re-authored here); the
  // title appears only when the payload carries the block.
  if (m.medHistory != null) titles.add(m.medHistory!.title);
  if (m.patterns != null) titles.add(patternsSectionTitle);
  if (m.logData.isNotEmpty) titles.add('Log data');
  if (m.renderedQuestions.isNotEmpty) {
    titles.add('Questions for Brad');
  }
  final corr = m.correlations;
  if ((corr['text'] is String && (corr['text'] as String).isNotEmpty) ||
      (corr['lines'] is List && (corr['lines'] as List).isNotEmpty)) {
    titles.add('Appendix · Correlations');
  }
  // Labs AI Integration (SPEC §3b): the labs section sits after
  // the correlations appendix and before data availability,
  // only when this generation included labs.
  if (m.labs?.isIncluded == true) {
    titles.add('Lab results');
  }
  if (availability.isNotEmpty || m.dataAvailability.isNotEmpty) {
    titles.add('Data availability and source freshness');
  }
  // No 'Disclaimer' title: the disclaimer is the final-page
  // footer line (re-furniture spec), never a section.
  return titles;
}

/// Glyph fallback fonts for the designed PDF (fix round R1,
/// Juno app): the pdf package's Type1 Helvetica supports only
/// runes U+0000–U+00FF and THROWS on the em dash (—), en dash
/// (–), and arrow (→) the ruled strings carry — the old
/// `_pdfSafe` silently rewrote them to `-` / `->`, breaking
/// byte-parity with the server PDFs. Liberation Sans (OFL,
/// app assets) covers all three glyphs; every designed-PDF
/// text style carries it as `fontFallback`, so Helvetica stays
/// the primary face and only the uncovered glyphs render in
/// the fallback. When the assets cannot be loaded (a hermetic
/// test environment), [_pdfSafe] falls back to the old
/// substitutions so generation never crashes.
class DesignedPdfGlyphFonts {
  final pw.Font regular;
  final pw.Font bold;
  final pw.Font italic;
  const DesignedPdfGlyphFonts(this.regular, this.bold, this.italic);
}

/// Builds the glyph-font set from raw TTF bytes (test seam,
/// mirroring clinicianPdfFontsFromBytes).
DesignedPdfGlyphFonts designedPdfGlyphFontsFromBytes(
        Uint8List regularBytes, Uint8List boldBytes, Uint8List italicBytes) =>
    DesignedPdfGlyphFonts(
      pw.Font.ttf(ByteData.sublistView(regularBytes)),
      pw.Font.ttf(ByteData.sublistView(boldBytes)),
      pw.Font.ttf(ByteData.sublistView(italicBytes)),
    );

final _designedGlyphFonts = ReportAssetFontCache<DesignedPdfGlyphFonts>(
  const [
    'assets/fonts/LiberationSans-Regular.ttf',
    'assets/fonts/LiberationSans-Bold.ttf',
    'assets/fonts/LiberationSans-Italic.ttf',
  ],
  rootBundle.load,
  (bytes) => DesignedPdfGlyphFonts(
    pw.Font.ttf(bytes[0]),
    pw.Font.ttf(bytes[1]),
    pw.Font.ttf(bytes[2]),
  ),
);

DesignedPdfGlyphFonts? get _loadedGlyphFonts => _designedGlyphFonts.value;

/// Test seam: installs or clears the glyph fonts without loading assets.
void debugSetDesignedPdfGlyphFonts(DesignedPdfGlyphFonts? fonts) =>
    _designedGlyphFonts.reset(fonts);

/// Resolves the shared glyph load before any rendering uses fallback glyphs.
Future<DesignedPdfGlyphFonts?> loadDesignedPdfGlyphFonts() =>
    _designedGlyphFonts.load();

bool get _glyphsAvailable => _loadedGlyphFonts != null;

/// With glyph fonts loaded this is the identity — the real
/// glyphs reach the page through the styles' fontFallback.
/// Without them (asset load failed) it applies the legacy
/// substitutions rather than crashing the Type1 layout.
String _pdfSafe(String s) => _glyphsAvailable
    ? s
    : s.replaceAll('—', '-').replaceAll('–', '-').replaceAll('→', '->');

/// Splits prose into chunks of at most [maxChars] characters.
///
/// Returns trimmed, non-empty segments, and EVERY segment is
/// at most [maxChars] long — a hard guarantee, not a target.
/// Packing prefers sentence boundaries (`.`, `!`, `?` followed
/// by a space or the end of the text) and line boundaries: whole
/// sentences/lines are packed together first. A single sentence
/// longer than [maxChars] splits at the last space within the
/// limit; a single token longer than [maxChars] hard-splits at
/// [maxChars]. Joining the segments of a normal prose input
/// with single spaces reproduces the input with whitespace
/// runs collapsed.
List<String> splitProseChunks(String text, {int maxChars = 1500}) {
  if (maxChars < 1) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }
  // Atoms: one per sentence, broken at line boundaries first.
  // Each atom's internal whitespace runs are collapsed, so the
  // atoms joined with single spaces are the normalized input.
  final atoms = <String>[];
  for (final rawLine in text.split('\n')) {
    final line = rawLine.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isEmpty) continue;
    var start = 0;
    var i = 0;
    while (i < line.length) {
      final c = line[i];
      if ((c == '.' || c == '!' || c == '?') &&
          (i + 1 == line.length || line[i + 1] == ' ')) {
        atoms.add(line.substring(start, i + 1));
        start = i + 1;
        while (start < line.length && line[start] == ' ') {
          start++;
        }
        i = start;
        continue;
      }
      i++;
    }
    if (start < line.length) atoms.add(line.substring(start));
  }
  final out = <String>[];
  var current = '';
  void flush() {
    if (current.isNotEmpty) {
      out.add(current);
      current = '';
    }
  }

  for (final atom0 in atoms) {
    var atom = atom0;
    while (true) {
      if (current.isNotEmpty) {
        if (current.length + 1 + atom.length <= maxChars) {
          current = '$current $atom';
          break;
        }
        flush();
        continue; // place the atom into the now-empty current
      }
      if (atom.length <= maxChars) {
        current = atom;
        break;
      }
      // The atom alone exceeds the bound: split at the last
      // space within the limit, or hard-split a spaceless token.
      final cutSpace = atom.lastIndexOf(' ', maxChars);
      if (cutSpace > 0) {
        out.add(atom.substring(0, cutSpace));
        atom = atom.substring(cutSpace + 1);
      } else {
        out.add(atom.substring(0, maxChars));
        atom = atom.substring(maxChars).trimLeft();
      }
      if (atom.isEmpty) break;
    }
  }
  flush();
  return out;
}

/// Builds the designed report PDF bytes from [m] alone.
///
/// Round-2 layout strategy (founder preview directive, Dec 2,
/// 2026: "Tighten it so sections flow across pages"): the
/// primary build FLOWs — every section is emitted as a list of
/// small Inseparable card pieces (head piece = card top +
/// title + first content chunks; one piece per following
/// chunk; the last piece closes the card). Each piece is
/// atomic, so a piece either fits whole or moves whole: the
/// pdf engine never paints a content-free card fragment (the
/// Vera C5 hazard that killed the round-1 spanning build,
/// where a decorated spanning Container painted a full-height
/// empty fragment whenever its head deferred), and sections
/// pack at the mock's density instead of jumping whole to a
/// fresh page. Sections whose content is one indivisible
/// chunk (the two-column Rows) stay single closed
/// cards in the flow build.
///
/// Fallback chain (Vera round-2 Finding 2): if the flow build
/// fails to save, the document is rebuilt with every section
/// kept together whole (the round-1 primary); if THAT fails
/// (a whole section taller than a page), the last resort is
/// the spanning build (the round-1 fallback form), whose
/// sections span pages with every chunk in the flow — the
/// Inseparable head carries the title only, since a head
/// bundling chunks cannot be placed when the first chunk is
/// the tall one. The true guarantee, stated exactly:
/// generation never crashes on a long section whose
/// individual chunks each fit a page. A single chunk taller
/// than a page remains beyond every build — an engine
/// limitation measured in the round-2 fix round (in pdf
/// 3.12.0 a prose Text splits only as a direct MultiPage
/// child with TextOverflow.span, never nested inside a
/// card; no builder emits such a chunk — prose chunks are
/// bounded paragraphs, the largest observed ≈400 chars
/// against a ≈4,700-char page). The Patterns and Log-data
/// builders enforce the prose-chunk bound with
/// splitProseChunks (~1,500 chars), so no emitted prose chunk
/// can approach page height. That bound also forecloses the
/// release failure mode an over-page chunk would hit: the
/// engine's page-count stop is assert-gated and vanishes in
/// release, so such a chunk would allocate pages unboundedly
/// (a hang), not fail cleanly. The spanning tier re-opens
/// the C5 fragment hazard in theory, which is why it runs
/// only when both atomic builds have already failed. A
/// section box never renders without content in the flow
/// and keep-together builds.
Future<List<int>> buildDesignedReportPdfBytes(
  ComputedMetrics m, {
  required DateTime generatedAt,
  ReportPdfThemeChoice theme = ReportPdfThemeChoice.light,
  String? weeklyLine,
  List<ComputedAvailabilityEntry> availability = const [],
}) async {
  // R1: the glyph fallback fonts must be resolved before any
  // _pdfSafe call decides between real glyphs and substitutions.
  await loadDesignedPdfGlyphFonts();
  try {
    return await _buildDesignedDocument(
      m,
      generatedAt: generatedAt,
      theme: theme,
      weeklyLine: weeklyLine,
      availability: availability,
      keepTogetherSections: false,
    ).save();
  } catch (_) {
    try {
      return await _buildDesignedDocument(
        m,
        generatedAt: generatedAt,
        theme: theme,
        weeklyLine: weeklyLine,
        availability: availability,
        keepTogetherSections: true,
      ).save();
    } catch (_) {
      return _buildDesignedDocument(
        m,
        generatedAt: generatedAt,
        theme: theme,
        weeklyLine: weeklyLine,
        availability: availability,
        keepTogetherSections: false,
        spanningSections: true,
      ).save();
    }
  }
}

pw.Document _buildDesignedDocument(
  ComputedMetrics m, {
  required DateTime generatedAt,
  required ReportPdfThemeChoice theme,
  String? weeklyLine,
  List<ComputedAvailabilityEntry> availability = const [],
  required bool keepTogetherSections,
  bool spanningSections = false,
}) {
  final pal = ReportPdfPalette.of(theme);
  final base = pw.Font.helvetica();
  final bold = pw.Font.helveticaBold();
  final italic = pw.Font.helveticaOblique();
  pw.TextStyle st(double size,
          {bool b = false, bool i = false, PdfColor? c, double? ls}) =>
      pw.TextStyle(
        font: b ? bold : (i ? italic : base),
        // R1: glyph fallback — Helvetica cannot encode —, –, →;
        // the matching Liberation weight supplies those glyphs.
        fontFallback: _loadedGlyphFonts == null
            ? const []
            : [
                b
                    ? _loadedGlyphFonts!.bold
                    : (i
                        ? _loadedGlyphFonts!.italic
                        : _loadedGlyphFonts!.regular),
              ],
        fontSize: size,
        color: c ?? pal.text,
        letterSpacing: ls,
      );
  final titleStyle = st(20, b: true, c: pal.title);
  final sectionTitleStyle = st(10, b: true, c: pal.accent, ls: 1.2);
  final body = st(10);
  final bodySmall = st(9, c: pal.muted);
  final cellStyle = st(9.5);
  final cellBold = st(9.5, b: true);
  // FURNITURE-SPEC styles: gray small-caps column heads inside
  // cards, shaded-band table heads, italic in-card footnotes.
  final colHead = st(9, b: true, c: pal.muted, ls: 0.75);
  final bandHead = st(9, b: true, c: pal.headerText);
  final footnote = st(9, i: true, c: pal.muted);
  final chartTitle = st(9, b: true, c: pal.muted, ls: 0.9);
  final chartNote = st(8, c: pal.muted);

  pw.Widget divider() => pw.Container(
        height: 0.7,
        color: pal.hairline,
        margin: const pw.EdgeInsets.symmetric(vertical: 7),
      );

  // Trend pill badge (spec §4): rounded-full fill + bold text,
  // with the ▲/▼ drawn as a vector path (Helvetica has no such
  // glyphs — vector triangles keep the font set clean). The
  // Align keeps the pill snug to its text inside table cells
  // (a bare Container stretches to the cell and its radius
  // clips into a leaf shape).
  pw.Widget pill(String trend) {
    final (bg, fg) = pal.pillColors(trend);
    final up = trend == 'Better';
    final down = trend == 'Worse';
    return pw.Align(
      alignment: pw.Alignment.centerLeft,
      child: pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
        decoration: pw.BoxDecoration(
          color: bg,
          borderRadius: pw.BorderRadius.circular(8.5),
        ),
      child: pw.Row(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          if (up || down) ...[
            pw.CustomPaint(
              size: const PdfPoint(7, 6),
              painter: (canvas, size) {
                canvas.setFillColor(fg);
                if (up) {
                  canvas
                    ..moveTo(3.5, 6)
                    ..lineTo(7, 0)
                    ..lineTo(0, 0)
                    ..closePath()
                    ..fillPath();
                } else {
                  canvas
                    ..moveTo(3.5, 0)
                    ..lineTo(7, 6)
                    ..lineTo(0, 6)
                    ..closePath()
                    ..fillPath();
                }
              },
            ),
            pw.SizedBox(width: 4),
          ],
          pw.Text(trend, style: st(9, b: true, c: fg)),
        ],
        ),
      ),
    );
  }

  // One bulleted line: a drawn dot + wrapped text (spec §3).
  pw.Widget bulletLine(String text) => pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 4.5),
            child: pw.Container(
              width: 3.5,
              height: 3.5,
              decoration: pw.BoxDecoration(
                  shape: pw.BoxShape.circle, color: pal.text),
            ),
          ),
          pw.SizedBox(width: 6),
          pw.Expanded(child: pw.Text(_pdfSafe(text), style: body)),
        ],
      );

  // The Patterns AVENUE tag (spec §11): a small outlined pill.
  pw.Widget avenueTag() => pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: pal.accent, width: 0.8),
          borderRadius: pw.BorderRadius.circular(8),
        ),
        child: pw.Text('AVENUE', style: st(8, b: true, c: pal.accent)),
      );

  // Vera C5: a section box must never render without its
  // content. Round 2 (founder directive: sections FLOW across
  // pages) — a section is a list of CHUNKS (rows, entries,
  // paragraphs: the natural break units its builder supplies)
  // emitted as card PIECES:
  //   head piece  — card top (top border + rounded top
  //     corners + fill), the title, and the first [headChunks]
  //     chunks, all in one Inseparable: the title can never
  //     strand alone and the card never opens empty.
  //   middle pieces — one chunk each between the card's side
  //     borders, Inseparable.
  //   last piece — the final chunk plus the card's bottom
  //     border, rounded bottom corners, bottom padding, and
  //     the 13.5 card gap as its bottom margin.
  // Every piece is atomic, so a piece fits whole or moves
  // whole — unlike a decorated spanning Container (round 1's
  // abandoned build), which painted a full-height EMPTY
  // fragment on any page where its head deferred. A section
  // break therefore falls only between chunks, and the card's
  // fill + side borders mark the continuation on the next
  // page; headers are NOT repeated on continuation pages (the
  // engine offers no position feedback in a single pass —
  // documented design call, round 2). In the fallback build
  // (keepTogetherSections) and for sections that hold a
  // single chunk, the section stays the round-1 single closed
  // Inseparable card. No call site passes keepTogether
  // anymore — the Verdict flows like every other prose
  // section (round 3).
  pw.Widget cardPiece(pw.Widget child,
      {bool top = false, bool bottom = false}) {
    // The fragment's fill and border are PAINTED around the
    // content (a per-side pw.Border cannot carry a radius —
    // the engine asserts uniform borders only). The rounded
    // rect is shifted 12pt past each OPEN side and clipped to
    // the piece, so an open side shows straight side borders
    // and fill running to the piece's edge (the card visibly
    // continues), while a closed side keeps the mock's 10pt
    // corners and full border.
    //
    // CANVAS GEOMETRY (Vera round-2 Finding 1): the pdf
    // package's CustomPaint canvas is BOTTOM-UP — y = 0 is
    // the piece's BOTTOM edge and y grows upward (the same
    // convention _chartWidget and the pill painter use). The
    // rect's bottom edge (dy) is therefore anchored to the
    // piece's BOTTOM side: dy = 0 when the bottom is closed,
    // −12 when it is open; the rect's height extends it 12pt
    // past the top whenever the top is open. The first
    // round-2 build anchored dy to `top` instead and painted
    // every fragment's caps inverted (head pieces closed at
    // the bottom, last pieces open at the bottom) — measured
    // on 200-dpi border scans in VERA-app-r2.md.
    void paintFragment(PdfGraphics canvas, PdfPoint size,
        {required bool stroke}) {
      final dy = bottom ? 0.0 : -12.0;
      final dh = size.y + (top ? 0.0 : 12.0) + (bottom ? 0.0 : 12.0);
      canvas
        ..saveContext()
        ..drawRect(0, 0, size.x, size.y)
        ..clipPath();
      if (stroke) {
        canvas
          ..setStrokeColor(pal.border)
          ..setLineWidth(0.75)
          ..drawRRect(
              0.375, dy + 0.375, size.x - 0.75, dh - 0.75, 9.625, 9.625)
          ..strokePath();
      } else {
        canvas
          ..setFillColor(pal.card)
          ..drawRRect(0, dy, size.x, dh, 10, 10)
          ..fillPath();
      }
      canvas.restoreContext();
    }

    return pw.Inseparable(
      child: pw.Container(
        // Full card width always (coordinator Finding 3,
        // round-2 fix round): a piece sizes to its widest
        // child, so a piece whose content is one short Text
        // (the scorecard/LT footnote pieces) painted its fill
        // and border at the TEXT's width (415.128 / 404.679pt
        // measured in the round-2 evidence PDFs) instead of
        // the card's 523.28pt — the closing fragment visibly
        // stepped in from the card's right edge.
        width: double.infinity,
        margin: bottom ? const pw.EdgeInsets.only(bottom: 13.5) : null,
        child: pw.CustomPaint(
          painter: (canvas, size) =>
              paintFragment(canvas, size, stroke: false),
          foregroundPainter: (canvas, size) =>
              paintFragment(canvas, size, stroke: true),
          child: pw.Padding(
            padding: pw.EdgeInsets.fromLTRB(
                15, top ? 13.5 : 0, 15, bottom ? 13.5 : 0),
            child: child,
          ),
        ),
      ),
    );
  }

  List<pw.Widget> section(String title, List<pw.Widget> chunks,
      {int headChunks = 1, bool keepTogether = false}) {
    if (spanningSections && !keepTogether) {
      // Last-resort spanning form (the round-1 fallback,
      // reached only when both atomic builds failed): the
      // decorated box spans pages and every chunk flows inside
      // it, splitting between chunks. The Inseparable head
      // carries the title ONLY: bundling the first chunk(s)
      // into the head (the round-1 form) re-creates a
      // won't-fit failure when the first chunk is the tall
      // one — the head can never be placed and the build dies
      // with TooManyPagesException. The box's vertical
      // padding rides inside the flow — top pad first, bottom
      // pad last. Sections that pass keepTogether stay atomic
      // here too, as they did in round 1's builds (no call site
      // passes keepTogether anymore — round 3).
      final box = pw.Container(
        width: double.infinity,
        margin: const pw.EdgeInsets.only(bottom: 13.5),
        padding: const pw.EdgeInsets.symmetric(horizontal: 15),
        decoration: pw.BoxDecoration(
          color: pal.card,
          border: pw.Border.all(color: pal.border, width: 0.75),
          borderRadius: pw.BorderRadius.circular(10),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Inseparable(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(height: 13.5),
                  pw.Text(_pdfSafe(title).toUpperCase(),
                      style: sectionTitleStyle),
                  pw.SizedBox(height: 9),
                ],
              ),
            ),
            ...chunks,
            pw.SizedBox(height: 13.5),
          ],
        ),
      );
      return [box];
    }
    if (keepTogetherSections || keepTogether || chunks.length <= headChunks) {
      // Single closed card (round-1 form, geometry unchanged).
      final box = pw.Container(
        width: double.infinity,
        margin: const pw.EdgeInsets.only(bottom: 13.5),
        padding: const pw.EdgeInsets.symmetric(horizontal: 15),
        decoration: pw.BoxDecoration(
          color: pal.card,
          border: pw.Border.all(color: pal.border, width: 0.75),
          borderRadius: pw.BorderRadius.circular(10),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(height: 13.5),
            pw.Text(_pdfSafe(title).toUpperCase(),
                style: sectionTitleStyle),
            pw.SizedBox(height: 9),
            ...chunks,
            pw.SizedBox(height: 13.5),
          ],
        ),
      );
      return [pw.Inseparable(child: box)];
    }
    return [
      cardPiece(
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(_pdfSafe(title).toUpperCase(),
                style: sectionTitleStyle),
            pw.SizedBox(height: 9),
            ...chunks.take(headChunks),
          ],
        ),
        top: true,
      ),
      for (final chunk
          in chunks.skip(headChunks).take(chunks.length - headChunks - 1))
        cardPiece(chunk),
      cardPiece(chunks.last, bottom: true),
    ];
  }

  // One narrative subsection (Log data form, spec §12): a bold
  // headline + a prose paragraph. No Evidence:/Avenue: labels.
  // Round 3: long prose splits into multiple chunks (one per
  // splitProseChunks segment) so no chunk can approach page
  // height; the label rides the first segment's chunk and the
  // divider closes the last segment's chunk. Unsplit inputs
  // (and the evidence-empty case) emit exactly one chunk,
  // structurally identical to the former single block.
  List<pw.Widget> narrativeChunks(ComputedFindingItem f,
      {bool last = false}) {
    final segments = splitProseChunks(f.evidence);
    if (segments.length <= 1) {
      return [
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (f.label.isNotEmpty)
              pw.Text(_pdfSafe(f.label), style: cellBold),
            if (f.evidence.isNotEmpty)
              pw.Text(_pdfSafe(f.evidence), style: body),
            if (!last) divider(),
          ],
        ),
      ];
    }
    return [
      for (var i = 0; i < segments.length; i++)
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (i == 0 && f.label.isNotEmpty)
              pw.Text(_pdfSafe(f.label), style: cellBold),
            pw.Text(_pdfSafe(segments[i]), style: body),
            if (i == segments.length - 1 && !last) divider(),
          ],
        ),
    ];
  }

  // One Patterns finding (spec §11): bold title, narrative
  // paragraph, then the AVENUE pill at the START of the avenue
  // line with the avenue text flowing after it. Round 3: long
  // prose splits as in narrativeChunks — the label rides the
  // first segment's chunk, the avenue row rides the LAST
  // segment's chunk, and the divider (when !last) closes the
  // last segment's chunk. Unsplit inputs (and the
  // evidence-empty case) emit exactly one chunk, structurally
  // identical to the former single block.
  List<pw.Widget> patternChunks(ComputedPatternFinding f,
      {bool last = false}) {
    List<pw.Widget> avenueWidgets() => [
          pw.SizedBox(height: 3),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              avenueTag(),
              pw.SizedBox(width: 6),
              pw.Expanded(child: pw.Text(_pdfSafe(f.avenue), style: body)),
            ],
          ),
        ];
    final segments = splitProseChunks(f.evidence);
    if (segments.length <= 1) {
      return [
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (f.label.isNotEmpty)
              pw.Text(_pdfSafe(f.label), style: cellBold),
            if (f.evidence.isNotEmpty)
              pw.Text(_pdfSafe(f.evidence), style: body),
            if (f.avenue.isNotEmpty) ...avenueWidgets(),
            if (!last) divider(),
          ],
        ),
      ];
    }
    return [
      for (var i = 0; i < segments.length; i++)
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (i == 0 && f.label.isNotEmpty)
              pw.Text(_pdfSafe(f.label), style: cellBold),
            pw.Text(_pdfSafe(segments[i]), style: body),
            if (i == segments.length - 1 && f.avenue.isNotEmpty)
              ...avenueWidgets(),
            if (i == segments.length - 1 && !last) divider(),
          ],
        ),
    ];
  }

  final widgets = <pw.Widget>[];

  // 1 — Patient summary: focus line first (founder-directed,
  // stays), then THREE columns (spec §1): CONDITIONS / CURRENT
  // MEDICATIONS / KEY FACTS with small-caps gray column heads.
  if (m.patientSummaryFacts.isNotEmpty ||
      m.currentMedications.isNotEmpty ||
      m.focus.isPresent) {
    // C5/R2: the CONDITIONS column's empty form is the
    // server's `None listed` (a known-empty list, not an
    // unavailable value — the disclaimer reserves the dash for
    // the latter); other columns keep the dash.
    pw.Widget summaryColumn(String head, List<String> lines,
            {String emptyText = '—'}) =>
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(head, style: colHead),
            pw.SizedBox(height: 3),
            if (lines.isEmpty)
              pw.Text(_pdfSafe(emptyText), style: body)
            else
              for (final line in lines) pw.Text(_pdfSafe(line), style: body),
          ],
        );
    // One chunk: the focus line + 3-column Row are a single
    // indivisible composition, so the card stays whole.
    widgets.addAll(section('Patient summary', [
      pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      if (m.focus.isPresent) ...[
        pw.Text(_pdfSafe(m.focus.printedLine), style: st(10, i: true)),
        pw.SizedBox(height: 8),
      ],
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
              child: summaryColumn('CONDITIONS', [
            if (m.conditionsText.isNotEmpty) m.conditionsText,
          ], emptyText: 'None listed')),
          pw.SizedBox(width: 14),
          pw.Expanded(
              child: summaryColumn('CURRENT MEDICATIONS', [
            for (final med in m.currentMedications) med.designedLine,
          ])),
          pw.SizedBox(width: 14),
          pw.Expanded(child: summaryColumn('KEY FACTS', m.keyFactLines)),
        ],
      ),
      ]),
    ]));
  }

  // 2 — Verdict: bold lead + the narrative as a flowing
  // paragraph (supporting + tally) — the head piece carries
  // the title + headline + spacer, and the passage flows as
  // the closing piece. NO disclaimer here —
  // it is the final-page footer line (spec §2, addendum row 7).
  widgets.addAll(section('Verdict', [
    pw.Text(_pdfSafe(m.headline), style: st(14, b: true, c: pal.title)),
    pw.SizedBox(height: 5),
    pw.Text(
        _pdfSafe(m.supportingPassage.isNotEmpty
            ? '${m.supportingPassage} ${m.tallySentence}'
            : m.tallySentence),
        style: body),
  ], headChunks: 2));

  // 3 — Improvements and areas of concern.
  final imp = designedImprovements(m);
  if (!imp.isEmpty) {
    widgets.addAll(section('Improvements and areas of concern', [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('Improvements', style: cellBold),
                pw.SizedBox(height: 4),
                for (final line in imp.better)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 3),
                    child: bulletLine(line),
                  ),
                if (imp.better.isEmpty)
                  pw.Text('Nothing stood out.', style: bodySmall),
              ]),
        ),
        pw.SizedBox(width: 16),
        pw.Expanded(
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('Areas of concern', style: cellBold),
                pw.SizedBox(height: 4),
                for (final line in imp.worse)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 3),
                    child: bulletLine(line),
                  ),
                if (imp.worse.isEmpty)
                  pw.Text('Nothing stood out.', style: bodySmall),
              ]),
        ),
      ]),
    ]));
  }

  // 4 — Scorecard: a real table with a shaded header band,
  // plain metric names (no "Better when:" sublines) and pill
  // trend badges (spec §4).
  if (m.scorecard.isNotEmpty) {
    // Vera C5: His normal carries the longest strings in the
    // table ("0.0 days (30-day avg, per week)") — it gets the
    // widest data column so its text wraps inside the cell.
    const flexes = [200, 125, 125, 190, 135];
    widgets.addAll(section('Scorecard', [
      _bandRow(pal, flexes, [
        for (final h in [
          'METRIC',
          m.periodColumnHeader.toUpperCase(),
          m.priorColumnHeader.toUpperCase(),
          'HIS NORMAL',
          'TREND',
        ])
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(
                horizontal: 4, vertical: 5),
            child: pw.Text(_pdfSafe(h), style: bandHead),
          ),
      ]),
      for (final def in weeklyV2ScorecardRows)
        if (m.rowByKey(def.key) case final row?)
          _dataRow(pal, flexes, [
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 5),
              child: pw.Text(_pdfSafe(row.label), style: cellBold),
            ),
            for (final cell in [
              // Spec §4: plain values in cells (server
              // cleanCellDisplay parity).
              cleanCellDisplay(row, row.period, isNormal: false),
              cleanCellDisplay(row, row.prior, isNormal: false),
              cleanCellDisplay(row, row.displayNormal, isNormal: true),
            ])
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 5),
                child: pw.Text(_pdfSafe(cell), style: cellStyle),
              ),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 5),
              child: pill(row.trend),
            ),
          ]),
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(height: 6),
          pw.Text(_pdfSafe(m.normalNoteText ?? weeklyV2NormalNote),
              style: footnote),
          if (m.allTimeNoteText != null)
            pw.Text(_pdfSafe(m.allTimeNoteText!), style: footnote),
        ],
      ),
    ], headChunks: 2));
  }

  // 5 — Long-term trends: boxed, same table furniture as the
  // scorecard — shaded header band, pill directions (spec §5),
  // and the in-card footnote (C3/R3: the server composes the
  // identical sentence renderer-side; the Dart renderers print
  // the weeklyV2LongTermNote constant verbatim).
  if (m.longTermTrends.isNotEmpty) {
    const flexes = [200, 140, 140, 120];
    widgets.addAll(section('Long-term trends', [
      _bandRow(pal, flexes, [
        for (final h in [
          'METRIC',
          m.longTermEarlierLabel.toUpperCase(),
          m.longTermRecentLabel.toUpperCase(),
          'DIRECTION',
        ])
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(
                horizontal: 4, vertical: 5),
            child: pw.Text(_pdfSafe(h), style: bandHead),
          ),
      ]),
      for (final r in m.longTermTrends)
        _dataRow(pal, flexes, [
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Text(_pdfSafe(r.metric), style: cellBold),
          ),
          for (final v in [r.earlier, r.recent])
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 5),
              child: pw.Text(_pdfSafe(v), style: cellStyle),
            ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pill(r.direction),
          ),
        ]),
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(height: 6),
          pw.Text(_pdfSafe(weeklyV2LongTermNote), style: footnote),
        ],
      ),
    ], headChunks: 2));
  }

  // 6 — Charts: small multiples INSIDE two Charts cards (spec
  // §6): card 1 CHARTS (Daily Score, Minutes over 100 bpm, HR
  // spikes bars, Resting heart rate), card 2 CHARTS, CONTINUED
  // (HRV, Sleep, Peak heart rate, combined Blood pressure,
  // Calories bars). Single accent series color, dashed usual
  // line, no medication-change markers. A series with too
  // little data has already dropped out (designedChartSeries);
  // the grid reflows.
  {
    final display = m.designedChartSeries;
    const card1Keys = ['dailyScore', 'minutesOver100', 'spikeCount', 'restingHr'];
    final card1 = [
      for (final s in display)
        if (card1Keys.contains(s.key)) s,
    ];
    final card2 = [
      for (final s in display)
        if (!card1Keys.contains(s.key)) s,
    ];
    pw.Widget chartCell(ComputedChartSeries srs) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(_pdfSafe(srs.title).toUpperCase(), style: chartTitle),
            // R5: the server's chart note verbatim — dashed-line
            // usual WITH unit, or the fixed sub-note (HR spikes /
            // combined BP readings count / Calories).
            if (srs.chartNote.isNotEmpty)
              pw.Text(_pdfSafe(srs.chartNote), style: chartNote),
            pw.SizedBox(height: 3),
            _chartWidget(srs, pal, width: 238),
          ],
        );
    // Round 2: one chunk per chart row (the 10pt inter-row
    // gap folds into the following row's chunk) so the Charts
    // cards flow at row granularity like every other section.
    List<pw.Widget> multiples(List<ComputedChartSeries> list) => [
          for (var i = 0; i < list.length; i += 2)
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (i > 0) pw.SizedBox(height: 10),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Expanded(child: chartCell(list[i])),
                    pw.SizedBox(width: 17),
                    pw.Expanded(
                        child: i + 1 < list.length
                            ? chartCell(list[i + 1])
                            : pw.SizedBox()),
                  ],
                ),
              ],
            ),
        ];
    if (card1.isNotEmpty) {
      widgets.addAll(section('Charts', multiples(card1)));
    }
    if (card2.isNotEmpty) {
      widgets.addAll(section(
          card1.isNotEmpty ? 'Charts, continued' : 'Charts',
          multiples(card2)));
    }
  }

  // 7 — Grid (Day by day / Week by week / Month by month): a real
  // grid, columns chunked at 8, two-line headers.
  final gridWidgets = _gridWidgets(m,
      pal: pal,
      section: section,
      cellStyle: cellStyle,
      cellBold: cellBold,
      bandHead: bandHead,
      bodySmall: bodySmall);
  widgets.addAll(gridWidgets);

  // 8 — Notable days: two-column entries (mock p4) — bold date
  // with `Score NN` at the entry's right, the day's stats as ONE
  // wrapped prose line of ` · `-separated facts beneath.
  if (m.notableDays.isNotEmpty) {
    pw.Widget notableEntry(ComputedNotableDay d) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(_pdfSafe(shortDateLabel(d.date)), style: cellBold),
                pw.Spacer(),
                if (d.scoreText != null)
                  pw.Text(_pdfSafe(d.scoreText!), style: cellBold),
              ],
            ),
            pw.SizedBox(height: 2),
            pw.Text(_pdfSafe(d.statsProse), style: body),
          ],
        );
    widgets.addAll(section('Notable days', [
      for (var i = 0; i < m.notableDays.length; i += 2)
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (i > 0) divider(),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(child: notableEntry(m.notableDays[i])),
                pw.SizedBox(width: 16),
                pw.Expanded(
                    child: i + 1 < m.notableDays.length
                        ? notableEntry(m.notableDays[i + 1])
                        : pw.SizedBox()),
              ],
            ),
          ],
        ),
    ]));
  }

  // 9 — What medication changed: a real grid.
  {
    final chunks = <pw.Widget>[];
    if (m.medChangesInWindow.isEmpty) {
      // Statement form (spec §9): the no-changes line, then the
      // prior change under a bold `Most recent change:` lead —
      // one chunk, so the statement card stays whole.
      final recent = m.mostRecentChangeSummary;
      chunks.add(pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(_pdfSafe(m.noChangesText), style: body),
          if (recent != null) ...[
            pw.SizedBox(height: 4),
            pw.RichText(
              text: pw.TextSpan(children: [
                pw.TextSpan(
                    text: 'Most recent change: ',
                    style: st(10, b: true)),
                pw.TextSpan(text: _pdfSafe(recent), style: body),
              ]),
            ),
          ],
        ],
      ));
    } else {
      final shown = m.medChangesInWindow.length > 12
          ? m.medChangesInWindow.sublist(m.medChangesInWindow.length - 12)
          : m.medChangesInWindow;
      const flexes = [100, 340, 100];
      chunks.add(_bandRow(pal, flexes, [
        // C6: §9 Title Case header, matching the server
        // (Vera's §9 precedent) — this one table's header
        // is NOT uppercased like the band heads elsewhere.
        for (final h in ['Date', 'Change', 'Status'])
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(
                horizontal: 4, vertical: 5),
            child: pw.Text(_pdfSafe(h), style: bandHead),
          ),
      ]));
      for (final c in shown) {
        chunks.add(_dataRow(pal, flexes, [
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Text(shortDateLabel(c.changeDate),
                style: cellStyle),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Text(_pdfSafe(medChangePhrase(c)),
                style: cellStyle),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 5),
            child: pw.Text(
                c.kind == 'stop' ? 'Stopped' : 'Current',
                style: cellStyle),
          ),
        ]));
      }
      final unlisted = m.medChangesInWindow.length - shown.length;
      if (unlisted > 0) {
        final where = m.isAllTime ? 'on record' : 'in this period';
        chunks.add(pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(height: 5),
            pw.Text(
                unlisted == 1
                    ? 'And 1 earlier change $where is not listed here.'
                    : 'And $unlisted earlier changes $where are not listed here.',
                style: bodySmall),
          ],
        ));
      }
    }
    final appt = m.nextAppointmentLine;
    if (appt != null) {
      chunks.add(pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(height: 5),
          pw.Text(_pdfSafe(appt), style: body),
        ],
      ));
    }
    widgets.addAll(
        section(m.changedSectionTitle, chunks, headChunks: 2));
  }

  // 10 — Medication and intervention analysis (mock p4): the
  // current-med list as ONE paren-form line, then per drug a
  // bold `Name dose` subhead + a narrative paragraph composed
  // from the row's own strings; the overlap statement closes
  // the card as its footnote.
  if (m.currentMedications.isNotEmpty || m.medAnalysis.isNotEmpty) {
    // Round 2 chunks: one per drug (divider folded in), the
    // current-medications line leading the first chunk, the
    // closing overlap statement as the final chunk.
    pw.Widget drugChunk(int i, {required bool leadDivider}) =>
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (leadDivider) divider(),
            // R4f: analysis-section subheads carry the spaced
            // dose form (the summary list forms stay as stored).
            pw.Text(_pdfSafe(m.medAnalysis[i].analysisSubhead),
                style: cellBold),
            pw.Text(_pdfSafe(m.medAnalysis[i].narrativeParagraph),
                style: body),
            if (m.medAnalysis[i].overlap.isNotEmpty)
              pw.Text(_pdfSafe(m.medAnalysis[i].overlap),
                  style: footnote),
          ],
        );
    final chunks = <pw.Widget>[];
    if (m.currentMedications.isNotEmpty) {
      chunks.add(pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
              _pdfSafe(
                  'Current medications: ${m.currentMedicationsAnalysisLine}'),
              style: body),
          if (m.medAnalysis.isNotEmpty)
            drugChunk(0, leadDivider: true),
        ],
      ));
    } else if (m.medAnalysis.isNotEmpty) {
      chunks.add(drugChunk(0, leadDivider: false));
    }
    for (var i = 1; i < m.medAnalysis.length; i++) {
      chunks.add(drugChunk(i, leadDivider: true));
    }
    // The server's top-level overlap statement prints once,
    // after the rows, as the card's closing footnote (round-1
    // form: only when analysis rows exist).
    if (m.medAnalysis.isNotEmpty && m.medAnalysisOverlap.isNotEmpty) {
      chunks.add(pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          divider(),
          pw.Text(_pdfSafe(m.medAnalysisOverlap), style: footnote),
        ],
      ));
    }
    widgets.addAll(
        section('Medication and intervention analysis', chunks));
  }

  // 10b — Medication history (server medHistory block, Juno
  // JUNO-RULING.md): mirrors the server renderer (pdfReport.js)
  // immediately after the medication analysis section. Every
  // string prints FROM THE BLOCK (C6): the block's title as the
  // heading, its framing immediately under the heading in every
  // case (C1 — the first chunk carries the framing plus the
  // first content line so the head piece can never separate
  // them), then the block's empty line when there are no
  // entries, else each entry's templated line in block order.
  // Absent block: no section, no placeholder, no error.
  if (m.medHistory != null) {
    final h = m.medHistory!;
    final lines = h.sectionLines;
    widgets.addAll(section(h.title, [
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(_pdfSafe(lines.first), style: body),
          if (lines.length > 1) ...[
            pw.SizedBox(height: 5),
            pw.Text(_pdfSafe(lines[1]), style: body),
          ],
        ],
      ),
      for (var i = 2; i < lines.length; i++)
        pw.Text(_pdfSafe(lines[i]), style: body),
    ]));
  }

  // 11 — Patterns and avenues (spec §11): bold finding title,
  // narrative paragraph, AVENUE pill + avenue text. No intro
  // line, no Evidence:/Avenue: labels.
  if (m.patterns != null) {
    final p = m.patterns!;
    widgets.addAll(section(patternsSectionTitle, [
      if (p.isUnavailable)
        pw.Text(patternsUnavailableLine, style: body)
      else if (p.findings.isEmpty)
        pw.Text(patternsEmptyLine, style: body)
      else
        for (var i = 0; i < p.findings.length; i++)
          ...patternChunks(p.findings[i],
              last: i == p.findings.length - 1),
    ]));
  }

  // 12 — Log data: narrative subsections (spec §12) — the
  // designed form composed by ComputedMetrics.designedLogData.
  if (m.logData.isNotEmpty) {
    final items = m.designedLogData;
    widgets.addAll(section('Log data', [
      for (var i = 0; i < items.length; i++)
        ...narrativeChunks(items[i], last: i == items.length - 1),
    ]));
  }

  // 13 — Questions for Brad (section name exactly, spec §13).
  final questions = m.renderedQuestions;
  if (questions.isNotEmpty) {
    widgets.addAll(section('Questions for Brad', [
      // First chunk: the for-line + first question, so the
      // head piece carries both; each later question flows.
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(weeklyV2QuestionsForLine, style: bodySmall),
          pw.SizedBox(height: 5),
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 5),
            child: pw.Text(_pdfSafe('1. ${questions[0]}'),
                style: body),
          ),
        ],
      ),
      for (var i = 1; i < questions.length; i++)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 5),
          child: pw.Text(_pdfSafe('${i + 1}. ${questions[i]}'),
              style: body),
        ),
    ]));
  }

  // 14 — Appendix · Correlations (spec §14): scope line, then
  // per entry a bold title with its stat lines in two columns
  // (prose entries stay prose), caveat as the closing footnote.
  {
    final entries = m.appendixEntries;
    if (entries.isNotEmpty) {
      pw.Widget entryChunk(int i, {required bool leadDivider}) =>
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              if (leadDivider) divider(),
              if (entries[i].title != null)
                pw.Text(_pdfSafe(entries[i].title!), style: cellBold),
              if (entries[i].stats.length >= 2)
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Expanded(
                        child: pw.Text(_pdfSafe(entries[i].stats[0]),
                            style: body)),
                    pw.SizedBox(width: 16),
                    pw.Expanded(
                        child: pw.Text(
                            _pdfSafe(
                                entries[i].stats.sublist(1).join(' ')),
                            style: body)),
                  ],
                )
              else if (entries[i].stats.isNotEmpty)
                pw.Text(_pdfSafe(entries[i].stats.first), style: body),
            ],
          );
      widgets.addAll(section('Appendix · Correlations', [
        // First chunk: the scope line (with its divider) leads
        // the first entry, matching the round-1 order.
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (m.appendixScope.isNotEmpty) ...[
              pw.Text(_pdfSafe(m.appendixScope), style: body),
              divider(),
            ],
            entryChunk(0, leadDivider: false),
          ],
        ),
        for (var i = 1; i < entries.length; i++)
          entryChunk(i, leadDivider: true),
        if (m.appendixCaveat.isNotEmpty)
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              divider(),
              pw.Text(_pdfSafe(m.appendixCaveat), style: footnote),
            ],
          ),
      ]));
    }
  }

  // 14b — Lab results (SPEC §3b, Labs AI Integration): present
  // ONLY when this generation carried the owner's per-generation
  // labs authorization and eligible labs exist in span. Mirrors
  // the server renderer (pdfReport.js §14b): Juno I-04 title,
  // server-rendered callouts first, then per draw the bold
  // header, the I-09 provenance line, panel subheads, and the
  // stored-string rows; the I-10 generation line and the I-13
  // closing disclaimer end the section. No other framing or
  // summary language may appear in this section.
  if (m.labs?.isIncluded == true) {
    final pieces = m.labs!.sectionPieces(fullDateLabel(
        '${generatedAt.year.toString().padLeft(4, '0')}-'
        '${generatedAt.month.toString().padLeft(2, '0')}-'
        '${generatedAt.day.toString().padLeft(2, '0')}'));
    widgets.addAll(section('Lab results', [
      for (final piece in pieces)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 3),
          child: pw.Text(_pdfSafe(piece.text),
              style: piece.bold ? cellBold : body),
        ),
    ]));
  }

  // 15 — Data availability and source freshness: compact
  // humanized lines in THREE columns (spec §15), column-major
  // like the server renderer. Raw source keys never print —
  // ComputedAvailabilityEntry.compactLine carries human names.
  final avail = m.dataAvailability.isNotEmpty
      ? m.dataAvailability
      : availability;
  if (avail.isNotEmpty) {
    final lines = [for (final e in avail) e.compactLine];
    final perCol = (lines.length / 3).ceil();
    widgets.addAll(section('Data availability and source freshness', [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var c = 0; c < 3; c++) ...[
            if (c > 0) pw.SizedBox(width: 12),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (final line
                      in lines.skip(c * perCol).take(perCol))
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(bottom: 3),
                      child: pw.Text(_pdfSafe(line), style: st(9)),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    ]));
  }

  // 16 — Disclaimer: printed exactly once, as the final-page
  // footer line (spec: Page & card system) — see the MultiPage
  // footer below; no standalone section, never in the Verdict.

  final doc = pw.Document(
    title: _pdfSafe(m.snapshotTitle),
    keywords: designedReportPdfV1,
  );
  doc.addPage(pw.MultiPage(
    maxPages: 60,
    pageTheme: pw.PageTheme(
      pageFormat: PdfPageFormat.a4,
      // FURNITURE-SPEC geometry: margin 36pt, content 523pt;
      // the footer baseline sits 24pt above the bottom edge.
      margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 30),
      theme: pw.ThemeData.withFont(
        base: base,
        bold: bold,
        italic: italic,
        boldItalic: bold,
      ),
      // Vera C7: the page background bleeds to the paper edge
      // (FullPage ignores the content margins), like the
      // server's dark PDF — no white frame on dark pages.
      buildBackground: (_) => pw.FullPage(
        ignoreMargins: true,
        child: pw.Container(color: pal.page),
      ),
    ),
    header: (ctx) {
      if (ctx.pageNumber != 1) return pw.SizedBox();
      // Title block (spec): `TABS` eyebrow left + `Generated
      // <Mon D, YYYY>` right-aligned on the SAME line (no time,
      // no range parenthetical); the unprefixed snapshot title;
      // the `Tyson Scadden · Prepared for Brad Richards`
      // subtitle. Flowing Column — a long all-time title wraps
      // without overlapping anything.
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('TABS',
                  style: st(11, b: true, c: pal.accent, ls: 1.5)),
              pw.Spacer(),
              pw.Text('Generated ${_generatedDateLabel(generatedAt)}',
                  style: st(9, c: pal.muted)),
            ],
          ),
          pw.SizedBox(height: 6),
          pw.Text(_pdfSafe(m.snapshotTitle), style: titleStyle),
          pw.SizedBox(height: 3),
          pw.Text(_pdfSafe('Tyson Scadden · Prepared for Brad Richards'),
              style: st(10, c: pal.muted)),
          if (weeklyLine != null) ...[
            pw.SizedBox(height: 4),
            pw.Text(_pdfSafe(weeklyLine), style: body),
          ],
          pw.SizedBox(height: 14),
        ],
      );
    },
    footer: (ctx) => pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        // The disclaimer prints exactly once in the document:
        // as the final page's italic footer line, bottom-left.
        pw.Expanded(
          child: ctx.pageNumber == ctx.pagesCount
              ? pw.Text(_pdfSafe(m.disclaimerText),
                  style: st(9, i: true, c: pal.muted))
              : pw.SizedBox(),
        ),
        pw.SizedBox(width: 12),
        pw.Text('Page ${ctx.pageNumber}', style: st(8.5, c: pal.muted)),
      ],
    ),
    build: (_) => widgets,
  ));
  return doc;
}

const _pdfMonthShort = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// `Nov 30, 2026` for the title block's Generated line (spec:
/// date only — no time, no range parenthetical).
String _generatedDateLabel(DateTime d) =>
    '${_pdfMonthShort[d.month - 1]} ${d.day}, ${d.year}';

/// The y-axis bounds of one drawn chart: the series' own range
/// with an 8% pad on each side, a 1-unit span when every value is
/// equal, and — for a count or an amount, which cannot go
/// negative — a floor pinned at zero.
///
/// Dec 28, 2026: the floor used to be set to zero BEFORE the pad
/// was subtracted, so the pad carried it back under zero and a
/// real report printed an HR-spikes axis starting at -4 and a
/// calories axis starting at -53.
({double min, double max}) reportChartAxisBounds({
  required List<double> values,
  required bool zeroFloor,
}) {
  var minV = values.reduce((a, b) => a < b ? a : b);
  var maxV = values.reduce((a, b) => a > b ? a : b);
  if (zeroFloor) minV = 0;
  if (maxV == minV) {
    maxV = minV + 1;
  } else {
    final pad = (maxV - minV) * 0.08;
    minV -= pad;
    maxV += pad;
  }
  if (zeroFloor && minV < 0) minV = 0;
  return (min: minV, max: maxV);
}

/// One drawn chart (package:pdf CustomPaint): line series with
/// the his-usual dashed reference, null gaps broken, hairline
/// grid lines, day-number x-labels at ≤31 days (thinned date
/// labels beyond); bars for HR spikes and Calories; blood
/// pressure as systolic + dashed diastolic on ONE plot.
pw.Widget _chartWidget(ComputedChartSeries s, ReportPdfPalette pal,
    {double width = 238}) {
  const height = 95.0;
  return pw.SizedBox(
    width: width,
    height: height,
    child: pw.CustomPaint(
      size: PdfPoint(width, height),
      painter: (canvas, size) {
        const left = 30.0;
        const right = 6.0;
        const top = 6.0;
        const bottom = 16.0;
        final w = size.x - left - right;
        final h = size.y - top - bottom;
        final values = <double>[
          for (final p in s.points)
            if (p.value != null) p.value!,
          for (final p in s.points) ...[
            if (p.systolic != null) p.systolic!,
            if (p.diastolic != null) p.diastolic!,
          ],
          if (s.normalRef != null) s.normalRef!,
        ];
        if (values.isEmpty) return;
        double minV;
        double maxV;
        final bounds = reportChartAxisBounds(
          values: values,
          zeroFloor: s.isBars || s.key == 'calories',
        );
        minV = bounds.min;
        maxV = bounds.max;
        double xFor(int i) =>
            left + (s.points.length <= 1 ? w / 2 : w * i / (s.points.length - 1));
        double yFor(double v) => bottom + h * (v - minV) / (maxV - minV);
        final font = canvas.defaultFont;
        void label(String t, double x, double y, PdfColor c) {
          if (font == null) return;
          canvas.setFillColor(c);
          canvas.drawString(font, 6.5, t, x, y);
        }

        // Grid lines (hairline) + axes + y min/max labels.
        canvas
          ..setStrokeColor(pal.gridLine)
          ..setLineWidth(0.5);
        for (final f in [0.25, 0.5, 0.75, 1.0]) {
          canvas.drawLine(left, bottom + h * f, left + w, bottom + h * f);
        }
        canvas.strokePath();
        canvas
          ..setStrokeColor(pal.hairline)
          ..setLineWidth(0.7)
          ..drawLine(left, bottom, left, bottom + h)
          ..drawLine(left, bottom, left + w, bottom)
          ..strokePath();
        void yLabel(String t, double y) =>
            label(t, left - t.length * 3.8 - 3, y, pal.muted);
        yLabel(s.formatValue(maxV), bottom + h - 3);
        yLabel(s.formatValue(minV), bottom);
        // X labels: day numbers for ≤31-day ranges; thinned
        // MM-DD labels beyond (at most 6 across the range).
        final n = s.points.length;
        final step = n <= 6 ? 1 : (n / 6).ceil();
        for (var i = 0; i < n; i += step) {
          final d = s.points[i].date;
          if (d.length >= 10) {
            final text = n <= 31
                ? '${int.tryParse(d.substring(8, 10)) ?? d.substring(8, 10)}'
                : d.substring(5);
            label(text, xFor(i) - 8, 4, pal.muted);
          }
        }
        // His-usual dashed reference.
        if (s.normalRef != null && !s.isBars) {
          canvas
            ..setStrokeColor(pal.muted)
            ..setLineWidth(0.8)
            ..setLineDashPattern(const [4, 3])
            ..drawLine(left, yFor(s.normalRef!), left + w, yFor(s.normalRef!))
            ..strokePath()
            ..setLineDashPattern(const []);
        }
        void plotLine(double? Function(ComputedChartPoint) pick,
            PdfColor color,
            {bool dashed = false}) {
          canvas
            ..setStrokeColor(color)
            ..setLineWidth(1.4);
          if (dashed) canvas.setLineDashPattern(const [4, 3]);
          var pen = false;
          for (var i = 0; i < n; i++) {
            final v = pick(s.points[i]);
            if (v == null) {
              pen = false;
              continue;
            }
            if (pen) {
              canvas.drawLine(xFor(i - 1), yFor(pick(s.points[i - 1])!),
                  xFor(i), yFor(v));
            }
            pen = true;
          }
          canvas.strokePath();
          if (dashed) canvas.setLineDashPattern(const []);
          canvas.setFillColor(color);
          for (var i = 0; i < n; i++) {
            final v = pick(s.points[i]);
            if (v == null) continue;
            canvas
              ..drawEllipse(xFor(i), yFor(v), 1.6, 1.6)
              ..fillPath();
          }
        }

        if (s.isBars || s.key == 'calories') {
          canvas.setFillColor(pal.accent);
          final bw = (w / n) * 0.62;
          for (var i = 0; i < n; i++) {
            final v = s.points[i].value;
            if (v == null) continue;
            canvas
              ..drawRect(xFor(i) - bw / 2, bottom, bw, yFor(v) - bottom)
              ..fillPath();
          }
        } else if (s.isBloodPressure) {
          // Combined plot (spec §6): systolic solid accent,
          // diastolic dashed accent, both on the same axes.
          plotLine((p) => p.systolic, pal.accent);
          plotLine((p) => p.diastolic, pal.accent, dashed: true);
        } else {
          plotLine((p) => p.value, pal.accent);
        }
      },
    ),
  );
}

/// Round-2 table decomposition: a designed table is emitted
/// as row chunks — the shaded band row, then one chunk per
/// data row — so its section flows at row granularity. Flex
/// proportions are the round-1 pw.Table FlexColumnWidths
/// ×100 (Expanded flex is an int), so cell widths, and
/// therefore text wrapping, are unchanged; cell paddings and
/// row decorations are the round-1 TableRow forms verbatim.
pw.Widget _bandRow(
        ReportPdfPalette pal, List<int> flexes, List<pw.Widget> cells) =>
    pw.Container(
      decoration: pw.BoxDecoration(
        color: pal.headerBand,
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < cells.length; i++)
            pw.Expanded(flex: flexes[i], child: cells[i]),
        ],
      ),
    );

pw.Widget _dataRow(
        ReportPdfPalette pal, List<int> flexes, List<pw.Widget> cells) =>
    pw.Container(
      decoration: pw.BoxDecoration(
          border: pw.Border(
              bottom: pw.BorderSide(color: pal.hairline, width: 0.5))),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < cells.length; i++)
            pw.Expanded(flex: flexes[i], child: cells[i]),
        ],
      ),
    );

/// The grid section widgets: one box per column chunk (≤8
/// columns), rows emitted as flow chunks (band row + one chunk
/// per metric row), two-line headers (range + year), legend
/// and coverage note on the first chunk.
List<pw.Widget> _gridWidgets(
  ComputedMetrics m, {
  required ReportPdfPalette pal,
  required List<pw.Widget> Function(String, List<pw.Widget>,
          {int headChunks})
      section,
  required pw.TextStyle cellStyle,
  required pw.TextStyle cellBold,
  required pw.TextStyle bandHead,
  required pw.TextStyle bodySmall,
}) {
  pw.Widget headerCell(String topLine, String bottomLine) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 5),
        child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              // Header text takes the same _pdfSafe path as
              // every other string — the en-dash in a bucket
              // range ("Nov 1–7") prints as the real glyph via
              // the styles' fontFallback (fix round R1).
              pw.Text(_pdfSafe(topLine), style: bandHead),
              if (bottomLine.isNotEmpty)
                pw.Text(_pdfSafe(bottomLine), style: bandHead),
            ]),
      );

  List<pw.Widget> tableChunks(List<String> colTops,
      List<String> colBottoms, List<(String, List<String>)> rows) {
    // Round-1 widths: first column 2.2, data columns 1 each.
    final flexes = [220, for (var i = 0; i < colTops.length; i++) 100];
    return [
      _bandRow(pal, flexes, [
        headerCell('METRIC', ''),
        for (var i = 0; i < colTops.length; i++)
          headerCell(colTops[i], colBottoms[i]),
      ]),
      for (final (label, cells) in rows)
        _dataRow(pal, flexes, [
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 4),
            child: pw.Text(_pdfSafe(label), style: cellBold),
          ),
          for (final c in cells)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 4),
              child: pw.Text(_pdfSafe(c),
                  style: cellStyle, textAlign: pw.TextAlign.center),
            ),
        ]),
    ];
  }

  final out = <pw.Widget>[];
  const chunkSize = 8;
  if (m.gridRollupBuckets.isNotEmpty) {
    final buckets = m.gridRollupBuckets;
    for (var c0 = 0; c0 < buckets.length; c0 += chunkSize) {
      final chunk = buckets.skip(c0).take(chunkSize).toList();
      final tops = [for (final b in chunk) b.header];
      final bottoms = [
        for (final b in chunk)
          (DateTime.tryParse(b.start)?.year ?? '').toString(),
      ];
      final rows = <(String, List<String>)>[
        for (final (key, label) in weeklyRollupGridRows)
          (label, [for (final b in chunk) b.cellText(key)]),
      ];
      out.addAll(section(
        c0 == 0 ? m.designedGridTitle : '${m.designedGridTitle} (continued)',
        [
          ...tableChunks(tops, bottoms, rows),
          if (c0 == 0)
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.SizedBox(height: 6),
                pw.Text(
                    _pdfSafe(m.gridRollupLegend ??
                        '— means nothing was logged for that period. '
                            'n/a means the value is not in the source data.'),
                    style: bodySmall),
                if (m.gridRollupCoverageNote != null)
                  pw.Text(_pdfSafe(m.gridRollupCoverageNote!),
                      style: bodySmall),
                // The server prints the feeling gloss as the rollup
                // card's third footnote (Juno app observation).
                pw.Text(_pdfSafe(m.feelingGlossText), style: bodySmall),
              ],
            ),
        ],
        headChunks: 2,
      ));
    }
  } else if (m.grid.isNotEmpty) {
    final days = m.grid;
    for (var c0 = 0; c0 < days.length; c0 += chunkSize) {
      final chunk = days.skip(c0).take(chunkSize).toList();
      final tops = [for (final d in chunk) shortDateLabel(d.date)];
      final bottoms = [
        for (final d in chunk)
          (DateTime.tryParse(d.date)?.year ?? '').toString(),
      ];
      final rows = <(String, List<String>)>[
        for (final (key, label) in weeklyV2GridRows)
          (
            label,
            [
              for (final d in chunk)
                gridCellText(
                    key, d.cells[key] ?? const ComputedGridCell()),
            ],
          ),
      ];
      out.addAll(section(
        c0 == 0 ? m.designedGridTitle : '${m.designedGridTitle} (continued)',
        [
          ...tableChunks(tops, bottoms, rows),
          if (c0 == 0)
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.SizedBox(height: 6),
                pw.Text(_pdfSafe(weeklyV2GridLegend), style: bodySmall),
              ],
            ),
        ],
        headChunks: 2,
      ));
    }
  }
  return out;
}
