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
}) async {
  final doc = pw.Document();
  // Unified: a computedMetrics object renders the v2 layout at
  // EVERY range (the v2-markup path generalized); the legacy
  // narrative flow below serves only pre-unification held
  // results, and no raw template exists on either path (A1).
  final v2 = computedMetrics ?? snapshot.computedMetrics;
  final blocks = v2 != null
      ? parseSummaryBlocks(_v2Markup(v2))
      : parseSummaryBlocks(effectiveSummaryText(snapshot,
          aiSummary: aiSummary,
          isRawFallback: isRawFallback));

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

  // Header (page 1 only in native). Weekly Report v2: the ruled
  // snapshot title (Ruling 16.1) replaces the legacy title.
  place(
      pw.Text(
          v2?.snapshotTitle.replaceAll('–', '-') ??
              'Tabs Clinical Audit Report',
          style: _titleStyle),
      34);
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
      // Unified v2: the meta line is the object's own range label
      // + generated stamp (Juno §1.2: `[rangeLabel] · Generated:
      // [generatedAt]`, complete at every range — no second
      // day-count parenthetical). Legacy reports keep the native
      // meta line below.
      v2 != null
          ? '${v2.rangeLabelText.replaceAll('—', '-').replaceAll('–', '-')} · '
              'Generated: ${formatPdfGenerated(snapshot.generationTimestampMs)}'
          : reportMetaLine(snapshot),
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

/// Weekly Report v2 markup for [parseSummaryBlocks]: the range
/// label line, then each section as a `[SECTION]` header followed
/// by its lines — the single rendering from weekly_report_v2.dart
/// (mirror sections, then charts/appendix sections), so the PDF
/// and the in-app mirror print identical strings.
String _v2Markup(ComputedMetrics m) {
  // The pdf package's core Helvetica has no glyphs for —, – or →
  // (they render as notdef boxes — the same limit that made
  // _spanFor substitute · for •). The PDF flow substitutes the
  // closest core-font forms; the ruled byte-exact strings live in
  // weekly_report_v2.dart and in the in-app rendering, and the
  // server PDF (SPEC §5.3) is the typographic surface.
  String pdfSafe(String s) =>
      s.replaceAll('—', '-').replaceAll('–', '-').replaceAll('→', '->');
  // Unified: the range label comes from the object's labels
  // block at every range (Juno §1.2), never a hardcoded weekly
  // label. The mirror sections already carry the generalized
  // labels / rollup grid / Patterns section from the object.
  final b = StringBuffer()..writeln(pdfSafe(m.rangeLabelText));
  for (final s in [...weeklyV2MirrorSections(m), ...weeklyV2AppendixSections(m)]) {
    b
      ..writeln('[SECTION] ${s.title}')
      ..writeln(pdfSafe(s.lines.join('\n')));
  }
  return b.toString();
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
