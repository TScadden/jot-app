import 'dart:convert';

import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:crypto/crypto.dart';

/// Labs (DRAFT, Dec 2026) — shared data shapes for the LabCorp
/// import, the Labs screens, and the Labs API client.
///
/// LEGAL POSTURE (LEGAL-CHECK §4, ACCEPTANCE A2/A4) — binding on
/// every type in this file:
/// - Everything here is a REPRODUCTION of what the lab printed:
///   result literal, the lab's own flag marker, units and reference
///   interval exactly as printed. Nothing in this file (or anything
///   built on it) derives a flag by comparing a value to a range,
///   and nothing produces interpretation text.
/// - No `toString()` in this file includes a value, analyte name,
///   unit, range, or clinician — a stray string interpolation into a
///   log or crash report must never carry lab content (A4). The
///   `toString`s below print counts and ids only.

/// The lab's own flag marker, normalized from the report's printed
/// text (PARSER-DESIGN §2.3). Positive/Negative-style RESULTS are
/// not flags — they stay literal in [LabResultRow.resultLiteral]; a
/// flag exists only when the lab printed one in the flag position.
enum LabFlag {
  high('high', 'HIGH'),
  low('low', 'LOW'),
  abnormal('abnormal', 'ABNORMAL'),
  criticalHigh('critical_high', 'CRITICAL HIGH'),
  criticalLow('critical_low', 'CRITICAL LOW'),
  critical('critical', 'CRITICAL');

  /// Stable wire / DB string (jot-server `labs_results.flag`).
  final String wire;

  /// The chip label: the lab's marker, uppercased (mock: LOW / HIGH /
  /// ABNORMAL). JUNO COPY ITEM: the critical variants' chip labels
  /// are drafted, not ruled.
  final String chipLabel;

  const LabFlag(this.wire, this.chipLabel);

  static LabFlag? fromWire(String? s) {
    if (s == null) return null;
    for (final f in LabFlag.values) {
      if (f.wire == s) return f;
    }
    return null;
  }

  /// Normalizes ONE printed flag marker. Returns null for anything
  /// that is not a recognized LabCorp flag marker — the caller then
  /// treats the text as part of the result, never as a guessed flag.
  static LabFlag? fromPrinted(String raw) {
    final t = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    switch (t) {
      case 'h':
      case 'high':
        return LabFlag.high;
      case 'l':
      case 'low':
        return LabFlag.low;
      case 'a':
      case 'abnormal':
      case 'abn':
        return LabFlag.abnormal;
      case 'hh':
      case 'critical high':
      case 'crit high':
      case 'high critical':
        return LabFlag.criticalHigh;
      case 'll':
      case 'critical low':
      case 'crit low':
      case 'low critical':
        return LabFlag.criticalLow;
      case 'c':
      case 'critical':
      case 'crit':
      case 'alert':
        return LabFlag.critical;
    }
    return null;
  }
}

/// One parsed analyte row (report → panel → row).
class LabResultRow {
  final String? printedReportDate;
  final String? printedFlag;
  /// Server row id (null in a parse preview, before anything is
  /// stored). Used to open the row's trend by id — analyte names never
  /// travel in a URL.
  final String? id;
  final String panelName;
  final String analyteName;

  /// The result exactly as printed ("23.6", "Positive", "<0.5",
  /// "1:40"), flag text removed.
  final String resultLiteral;

  /// Numeric form ONLY when [resultLiteral] is purely numeric
  /// (PARSER-DESIGN §2.3). "<0.5", "1:40", "Positive" → null.
  final double? resultNumeric;

  final LabFlag? flag;

  /// Units as printed; empty string when the lab printed none.
  final String units;

  /// Reference interval as printed (never re-derived). Multi-line
  /// intervals keep their printed line breaks as '\n'. Empty when
  /// none was printed.
  final String referenceInterval;

  /// The report's own "Previous Result and Date" (ACCEPTANCE B5).
  final String? prevResultLiteral;

  /// ISO yyyy-MM-dd.
  final String? prevResultDate;

  /// 0-based position in the printed report (stable display order).
  final int rowOrder;

  const LabResultRow({
    this.id,
    this.printedReportDate,
    this.printedFlag,
    required this.panelName,
    required this.analyteName,
    required this.resultLiteral,
    required this.resultNumeric,
    required this.flag,
    required this.units,
    required this.referenceInterval,
    required this.prevResultLiteral,
    required this.prevResultDate,
    required this.rowOrder,
  });

  bool get isFlagged => flag != null;

  /// Wire shape for POST /api/labs/import (snake_case, the jot-server
  /// labs_results column names).
  Map<String, dynamic> toImportJson() => {
        'panel_name': panelName,
        'analyte_name': analyteName,
        'result_literal': resultLiteral,
        'result_numeric': resultNumeric,
        'flag': flag?.wire,
        'units': units,
        'reference_interval': referenceInterval,
        'prev_result_literal': prevResultLiteral,
        'prev_result_date': prevResultDate,
        'row_order': rowOrder,
      };

  static LabResultRow? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final analyte = raw['analyte_name'];
    final literal = raw['result_literal'];
    if (analyte is! String || literal is! String) return null;
    final n = raw['result_numeric'];
    final id = raw['id'];
    return LabResultRow(
      id: id is String && id.isNotEmpty ? id : null,
      panelName: '${raw['panel_name'] ?? ''}',
      analyteName: analyte,
      resultLiteral: literal,
      resultNumeric: n is num
          ? n.toDouble()
          : (n is String ? double.tryParse(n) : null),
      flag: LabFlag.fromWire(raw['flag'] as String?),
      printedFlag: raw['flag'] as String?,
      printedReportDate: raw['printed_report_date'] as String?,
      units: '${raw['units'] ?? ''}',
      referenceInterval: '${raw['reference_interval'] ?? ''}',
      prevResultLiteral: raw['prev_result_literal'] as String?,
      prevResultDate: _isoDateOrNull(raw['prev_result_date']),
      rowOrder: raw['row_order'] is num ? (raw['row_order'] as num).toInt() : 0,
    );
  }

  @override
  String toString() => 'LabResultRow(order: $rowOrder)';
}

/// A row the parser could not read (ACCEPTANCE B2). Named in the
/// preview and EXCLUDED from the import — never guessed, never
/// silently dropped. [visibleText] is the band's printed text so the
/// preview can name it; it lives on-device only and is never sent to
/// the server, logged, or reported.
class LabUnreadableRow {
  final int page;

  /// Best-effort label for the preview: the analyte cell when one was
  /// read, otherwise the band's visible text (trimmed, capped).
  final String label;
  final String visibleText;
  final LabUnreadableReason reason;

  const LabUnreadableRow({
    required this.page,
    required this.label,
    required this.visibleText,
    required this.reason,
  });

  @override
  String toString() => 'LabUnreadableRow(page: $page, reason: ${reason.name})';
}

enum LabUnreadableReason {
  /// Analyte present, result cell empty.
  missingResult,

  /// Result cell present but not a readable literal (garbled glyphs,
  /// replacement characters, punctuation only).
  unreadableResult,

  /// Previous Result and Date cell present but its date did not
  /// parse. (DRAFT CHOICE — see DRAFT-STATUS: the whole row is
  /// excluded rather than importing it without its previous result.)
  unreadablePrevious,

  /// Text in data columns with no analyte and no row to attach to.
  orphanCells,

  /// A page of an otherwise native-text PDF that carried no text
  /// layer (PARSER-DESIGN §3: never routed to the image-only path,
  /// accounted for here instead).
  pageWithoutText,
}

/// Parsed report (preview stage — nothing stored yet).
class LabReportDraft {
  /// ISO yyyy-MM-dd. The identity anchor (PARSER-DESIGN §2.5).
  final String drawDate;
  final String? reportedDate;
  final String? orderingClinician;

  /// 'labcorp_pdf' for this parser.
  final String source;

  /// Panel names in printed order (distinct).
  final List<String> panels;
  final List<LabResultRow> results;

  const LabReportDraft({
    required this.drawDate,
    required this.reportedDate,
    required this.orderingClinician,
    required this.source,
    required this.panels,
    required this.results,
  });

  int get panelCount => panels.length;
  int get resultCount => results.length;
  int get flaggedCount => results.where((r) => r.isFlagged).length;

  /// Report identity (PARSER-DESIGN §2.7): (draw date, panel set,
  /// result count). The server computes the SAME key from the
  /// payload (jot-server src/utils/labsImport.js) — the server's copy is
  /// authoritative; this one lets tests pin cross-implementation
  /// agreement. Labs v2: the source qualifies the key for every
  /// provider EXCEPT labcorp_pdf, whose v1 key stays byte-identical
  /// so reports stored under v1 dedupe exactly as before.
  String get reportIdentityKey => labReportIdentityKey(
      drawDate: drawDate,
      panelNames: panels,
      resultCount: resultCount,
      source: source);

  Map<String, dynamic> toImportJson() => {
        'draw_date': drawDate,
        'reported_date': reportedDate,
        'ordering_clinician': orderingClinician,
        'source': source,
        'panel_count': panelCount,
        'result_count': resultCount,
        'flagged_count': flaggedCount,
        'results': [for (final r in results) r.toImportJson()],
      };

  @override
  String toString() =>
      'LabReportDraft(panels: $panelCount, results: $resultCount)';
}

/// DRAFT FLAG (DRAFT-STATUS "row identity"): PARSER-DESIGN §2.7 says
/// row identity = (report, analyte, value, units). That tuple would
/// collapse the same analyte printed with the same value in two
/// different panels of ONE report (e.g. an IgG row in both an
/// immunoglobulin panel and a heavy/light-chain panel) and break the
/// B1 count (108 results / 26 panels / 0 unreadable — corrected
/// reference, Vera VERA-REVIEW.md R-1). This draft includes the panel name; the crew
/// rules whether to keep it. Must match jot-server
/// src/utils/labsImport.js ROW_IDENTITY_INCLUDES_PANEL.
const bool kLabRowIdentityIncludesPanel = true;

String labReportIdentityKey({
  required String drawDate,
  required List<String> panelNames,
  required int resultCount,
  String? source,
}) {
  final panels = panelNames.map(_identityNorm).toSet().toList()..sort();
  // Labs v2 (SPEC section 5): a Quest and a LabCorp report of the
  // same draw must never share a dedupe identity. The labcorp_pdf
  // key keeps the exact v1 input; changing it would re-import
  // every v1-stored LabCorp report as new.
  final raw = (source == null || source == 'labcorp_pdf')
      ? 'v1|$drawDate|${panels.join('\u001f')}|$resultCount'
      : 'v1|$source|$drawDate|${panels.join('\u001f')}|$resultCount';
  return sha256.convert(utf8.encode(raw)).toString();
}

String labRowIdentityKey({
  required String reportIdentityKey,
  required String panelName,
  required String analyteName,
  required String resultLiteral,
  required String units,
}) {
  final parts = [
    'v1',
    reportIdentityKey,
    if (kLabRowIdentityIncludesPanel) _identityNorm(panelName),
    _identityNorm(analyteName),
    _identityNorm(resultLiteral),
    _identityNorm(units),
  ];
  return sha256.convert(utf8.encode(parts.join('|'))).toString();
}

/// Identity normalization: case-fold + whitespace collapse only.
/// Mirrors jot-server src/utils/labsImport.js `norm()`.
String _identityNorm(String s) =>
    s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String? _isoDateOrNull(dynamic v) {
  if (v is! String || v.isEmpty) return null;
  final m = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(v);
  return m?.group(1);
}

// ── Stored (server) shapes ────────────────────────────────────────

/// One stored report as listed by GET /api/labs/reports.
class LabReportSummary {
  final String id;
  final String? drawDate;
  final LabsAiProvenance? aiProvenance;
  final String? reportedDate;
  final String? orderingClinician;
  final String source;
  final int panelCount;
  final int resultCount;
  final int flaggedCount;
  final List<String> panelNames;
  final bool includeInReports;
  final bool includeInFriendSharing;

  const LabReportSummary({
    required this.id,
    this.aiProvenance,
    required this.drawDate,
    required this.reportedDate,
    required this.orderingClinician,
    required this.source,
    required this.panelCount,
    required this.resultCount,
    required this.flaggedCount,
    required this.panelNames,
    required this.includeInReports,
    required this.includeInFriendSharing,
  });

  static LabReportSummary? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}';
    final draw = _isoDateOrNull(raw['draw_date']);
    final provenance = LabsAiProvenance.fromJson(raw['ai_provenance']);
    if (id.isEmpty || (draw == null && provenance == null)) return null;
    int asInt(dynamic v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    final panels = raw['panel_names'];
    return LabReportSummary(
      id: id,
      aiProvenance: provenance,
      drawDate: draw,
      reportedDate: _isoDateOrNull(raw['reported_date']),
      orderingClinician: raw['ordering_clinician'] as String?,
      source: '${raw['source'] ?? 'labcorp_pdf'}',
      panelCount: asInt(raw['panel_count']),
      resultCount: asInt(raw['result_count']),
      flaggedCount: asInt(raw['flagged_count']),
      panelNames:
          panels is List ? panels.whereType<String>().toList() : const [],
      includeInReports: raw['include_in_reports'] == true,
      includeInFriendSharing: raw['include_in_friend_sharing'] == true,
    );
  }

  @override
  String toString() => 'LabReportSummary($id)';
}

/// Total stored results across a set of report summaries — the
/// Labs header total (build-labs-total-count, ACCEPTANCE §3/§4).
/// One lab test = one stored result row: the server recomputes each
/// report's `result_count` from its stored rows at every import, so
/// this sum IS the stored-row total. Panels are groupings and are
/// never added; unreadable rows, declined files, and duplicate
/// imports contribute exactly what the stored rows say (zero,
/// zero, and once respectively) — nothing is adjusted here. This
/// is the ONLY implementation of the total; the header renders it
/// from the same list instance as the report cards.
int labTotalResultCount(List<LabReportSummary> reports) =>
    reports.fold(0, (sum, r) => sum + r.resultCount);

/// One stored report with its rows (GET /api/labs/reports/:id).
class LabReportDetail {
  final LabReportSummary summary;
  final List<LabResultRow> results;

  const LabReportDetail({required this.summary, required this.results});

  List<LabResultRow> get flagged =>
      results.where((r) => r.isFlagged).toList(growable: false);

  /// Panels in printed order with their rows.
  List<({String panel, List<LabResultRow> rows})> get panels {
    final order = <String>[];
    final byPanel = <String, List<LabResultRow>>{};
    final sorted = List<LabResultRow>.of(results)
      ..sort((a, b) => a.rowOrder.compareTo(b.rowOrder));
    for (final r in sorted) {
      byPanel.putIfAbsent(r.panelName, () {
        order.add(r.panelName);
        return <LabResultRow>[];
      }).add(r);
    }
    return [for (final p in order) (panel: p, rows: byPanel[p]!)];
  }

  @override
  String toString() => 'LabReportDetail(${summary.id})';
}

/// Import response (POST /api/labs/import), the landed step's counts.
class LabImportReceipt {
  final String reportId;

  /// True when the report identity matched a stored report.
  final bool reportAlreadyOnFile;
  final int resultsImported;
  final int duplicatesSkipped;
  final int flaggedCount;
  final int panelCount;

  /// Flagged analytes of this report that now have ≥ 2 parsed draws on
  /// file (landed step: "`<analyte>` trend updated · now N draws on
  /// file"). A count of stored draws — never a statement about values.
  final List<({String resultId, String analyteName, int drawsOnFile})>
      trendUpdates;

  const LabImportReceipt({
    required this.reportId,
    required this.reportAlreadyOnFile,
    required this.resultsImported,
    required this.duplicatesSkipped,
    required this.flaggedCount,
    required this.panelCount,
    this.trendUpdates = const [],
  });

  static LabImportReceipt? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    int asInt(dynamic v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? -1 : -1);
    final id = '${raw['report_id'] ?? ''}';
    final imported = asInt(raw['results_imported']);
    final skipped = asInt(raw['duplicates_skipped']);
    if (id.isEmpty || imported < 0 || skipped < 0) return null;
    final updates = <({String resultId, String analyteName, int drawsOnFile})>[];
    final rawUpdates = raw['trend_updates'];
    if (rawUpdates is List) {
      for (final u in rawUpdates) {
        if (u is! Map) continue;
        final rid = u['result_id'];
        final name = u['analyte_name'];
        final n = asInt(u['draws_on_file']);
        if (rid is String && name is String && n >= 2) {
          updates.add((resultId: rid, analyteName: name, drawsOnFile: n));
        }
      }
    }
    return LabImportReceipt(
      reportId: id,
      reportAlreadyOnFile: raw['report_already_on_file'] == true,
      resultsImported: imported,
      duplicatesSkipped: skipped,
      flaggedCount: asInt(raw['flagged_count']).clamp(0, 1 << 30),
      panelCount: asInt(raw['panel_count']).clamp(0, 1 << 30),
      trendUpdates: updates,
    );
  }

  @override
  String toString() =>
      'LabImportReceipt($reportId, imported: $resultsImported, skipped: $duplicatesSkipped)';
}

/// One point of an analyte's trend (GET /api/labs/trend). Only
/// PARSED draws on file are ever returned (ACCEPTANCE B7); the
/// "Previous Result and Date" column is display-on-the-row data and
/// is NOT a trend point (it was not a parsed draw).
class LabTrendPoint {
  final String reportId;
  final String drawDate;
  final String resultLiteral;
  final double? resultNumeric;
  final LabFlag? flag;
  final String units;
  final String referenceInterval;
  final List<String> reportPanelNames;

  const LabTrendPoint({
    required this.reportId,
    required this.drawDate,
    required this.resultLiteral,
    required this.resultNumeric,
    required this.flag,
    required this.units,
    required this.referenceInterval,
    required this.reportPanelNames,
  });

  static LabTrendPoint? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = '${raw['report_id'] ?? ''}';
    final draw = _isoDateOrNull(raw['draw_date']);
    final lit = raw['result_literal'];
    if (id.isEmpty || draw == null || lit is! String) return null;
    final n = raw['result_numeric'];
    final panels = raw['report_panel_names'];
    return LabTrendPoint(
      reportId: id,
      drawDate: draw,
      resultLiteral: lit,
      resultNumeric:
          n is num ? n.toDouble() : (n is String ? double.tryParse(n) : null),
      flag: LabFlag.fromWire(raw['flag'] as String?),
      units: '${raw['units'] ?? ''}',
      referenceInterval: '${raw['reference_interval'] ?? ''}',
      reportPanelNames:
          panels is List ? panels.whereType<String>().toList() : const [],
    );
  }

  @override
  String toString() => 'LabTrendPoint($reportId)';
}

// ── Display helpers (no intl dependency — BP tool precedent) ──────

const List<String> _labMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

/// "2026-02-04" → "Feb 4, 2026". Unparseable input is returned as-is.
String formatLabDate(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  if (m == null) return iso;
  final mo = int.parse(m.group(2)!);
  if (mo < 1 || mo > 12) return iso;
  return '${_labMonths[mo - 1]} ${int.parse(m.group(3)!)}, ${m.group(1)}';
}

/// "2025-07-25" → "Jul 25" (chart axis labels).
String formatLabDateShort(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  if (m == null) return iso;
  final mo = int.parse(m.group(2)!);
  if (mo < 1 || mo > 12) return iso;
  return '${_labMonths[mo - 1]} ${int.parse(m.group(3)!)}';
}
