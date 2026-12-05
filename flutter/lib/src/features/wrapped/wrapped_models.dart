import 'package:flutter/material.dart';

/// Tabs Wrapped — payload models (DESIGN.md §9, the server → app
/// contract both sides build to).
///
/// The server computes every stat, composes the deck, and composes
/// ALL card text from Juno-ruled templates; the app renders the
/// payload and invents NO copy. A card whose share form differs
/// from its in-app form (the Juno privacy ruling — e.g. medication
/// names redacted on share) carries separate [WrappedCard.shareBody]
/// / [WrappedCard.shareRows] variants in the payload; the app never
/// decides redaction, it only renders the variant it is handed.

/// Ship marker (DESIGN §11): the binary marker gate greps the
/// shipped AABs' libapp.so for this exact string. It is referenced
/// by the viewer (see wrapped_viewer.dart) so it survives into the
/// compiled binary on a real code path — never a dead constant.
const String kTabsWrappedMarker = 'tabsWrapped';

/// One stat row on a card face (label left, value right — the
/// prototype's `.row` shape). Rows are capped at 4 per card by the
/// server contract (§9); the parser keeps at most 4 defensively.
class WrappedRow {
  final String label;
  final String value;

  const WrappedRow({required this.label, required this.value});

  factory WrappedRow.fromJson(Map<String, dynamic> json) => WrappedRow(
    label: json['label']?.toString() ?? '',
    value: json['value']?.toString() ?? '',
  );

  Map<String, dynamic> toJson() => {'label': label, 'value': value};
}

/// Per-topic color fields (SPEC "Design of record" table): 160deg
/// three-stop gradients. The deck's color moves as the topics move;
/// adjacent different-topic cards never share a field because the
/// server assigns each card its topic's fieldId (§9 payload).
class WrappedField {
  final String id;
  final List<Color> stops;

  /// g8 (the body report) is the one light field — its text renders
  /// dark, exactly like the prototype's `.g8 { color:#1c1503 }`.
  final bool darkText;

  const WrappedField(this.id, this.stops, {this.darkText = false});

  LinearGradient get gradient => LinearGradient(
    begin: const Alignment(-0.34, -1),
    end: const Alignment(0.34, 1),
    colors: stops,
    stops: const [0, 0.55, 1],
  );

  Color get textColor => darkText ? const Color(0xFF1C1503) : Colors.white;
}

const Map<String, WrappedField> kWrappedFields = {
  'g1': WrappedField('g1', [
    Color(0xFF1E0A3C),
    Color(0xFF5B21B6),
    Color(0xFF9333EA),
  ]),
  'g2': WrappedField('g2', [
    Color(0xFF3B0764),
    Color(0xFF7C3AED),
    Color(0xFFC026D3),
  ]),
  'g3': WrappedField('g3', [
    Color(0xFF450A0A),
    Color(0xFFB91C1C),
    Color(0xFFF97316),
  ]),
  'g4': WrappedField('g4', [
    Color(0xFF500724),
    Color(0xFFBE123C),
    Color(0xFFFB7185),
  ]),
  'g5': WrappedField('g5', [
    Color(0xFF172554),
    Color(0xFF1D4ED8),
    Color(0xFF38BDF8),
  ]),
  'g6': WrappedField('g6', [
    Color(0xFF022C22),
    Color(0xFF047857),
    Color(0xFF34D399),
  ]),
  'g7': WrappedField('g7', [
    Color(0xFF1A2E05),
    Color(0xFF4D7C0F),
    Color(0xFFA3E635),
  ]),
  'g8': WrappedField('g8', [
    Color(0xFF3B2F0B),
    Color(0xFFA16207),
    Color(0xFFFACC15),
  ], darkText: true),
  'g9': WrappedField('g9', [
    Color(0xFF111827),
    Color(0xFF374151),
    Color(0xFF6B7280),
  ]),
  'g10': WrappedField('g10', [
    Color(0xFF082F2E),
    Color(0xFF0F766E),
    Color(0xFF2DD4BF),
  ]),
  'g11': WrappedField('g11', [
    Color(0xFF2E1065),
    Color(0xFF6D28D9),
    Color(0xFFF59E0B),
  ]),
  'g12': WrappedField('g12', [
    Color(0xFF0F0524),
    Color(0xFF312E81),
    Color(0xFF7C3AED),
  ]),
  'g13': WrappedField('g13', [
    Color(0xFF082F49),
    Color(0xFF0369A1),
    Color(0xFF22D3EE),
  ]),
};

/// Resolves a payload fieldId to its field; an unknown id falls
/// back to the framing field (g1) rather than crashing the deck.
WrappedField wrappedFieldFor(String? fieldId) =>
    kWrappedFields[fieldId] ?? kWrappedFields['g1']!;

/// One Wrapped card (§9 schema). All copy arrives in the payload.
class WrappedCard {
  final String cardId;
  final String streamId;
  final String fieldId;
  final String kicker;
  final String heroValue;
  final String? heroUnit;
  final String heroLabel;
  final String body;
  final List<WrappedRow> rows;

  /// The FOR SCALE panel text (SPEC: labeled, boxed, relational).
  /// Null = the card ships without a panel — absence is fine, a
  /// forced panel is not (ACCEPTANCE F-8).
  final String? forScale;

  /// The small estimation/provenance line at the foot. Null when
  /// the card's totals are complete-history (F-2).
  final String? sourceLine;

  /// Whether this slide carries the per-slide share button (D-5).
  /// Set by the Juno ruling via the server payload.
  final bool shareable;

  /// Share-variant body/rows, present only when the card's share
  /// form differs from its in-app form (§9). Null = the share form
  /// IS the in-app form.
  final String? shareBody;
  final List<WrappedRow>? shareRows;

  const WrappedCard({
    required this.cardId,
    required this.streamId,
    required this.fieldId,
    required this.kicker,
    required this.heroValue,
    this.heroUnit,
    required this.heroLabel,
    required this.body,
    this.rows = const [],
    this.forScale,
    this.sourceLine,
    this.shareable = false,
    this.shareBody,
    this.shareRows,
  });

  WrappedField get field => wrappedFieldFor(fieldId);

  bool get hasShareVariant => shareBody != null || shareRows != null;

  /// J-1.2: the cards whose share form DIFFERS from the in-app
  /// form — the regimen card (J-2 redacted form) and the five
  /// mined cards (J-3 count-only form). For these, a populated
  /// share variant is a hard precondition of sharing.
  bool get requiresShareVariant =>
      cardId == 'regimen' || cardId.startsWith('mined_');

  /// Both variant fields populated (J-1.2: "populated
  /// `shareBody` and `shareRows`" — either one missing or empty
  /// means the variant is absent; the parser already maps empty
  /// strings to null, and an empty rows list stays empty here).
  bool get hasCompleteShareVariant =>
      shareBody != null && shareRows != null && shareRows!.isNotEmpty;

  /// The effective shareability the UI acts on: the payload's
  /// [shareable] flag AND, for redacted cards, the J-1.2
  /// fail-safe — a redacted card missing either variant field is
  /// NOT shareable, and the app never falls back to exporting the
  /// in-app form. A missing variant is a server bug, not an app
  /// decision.
  bool get isShareable =>
      shareable && (!requiresShareVariant || hasCompleteShareVariant);

  /// The card as it renders on a SHARED image: share-variant fields
  /// substituted where the payload carries them, everything else
  /// identical. The app never edits the content itself (D-3).
  WrappedCard get shareVariant => !hasShareVariant
      ? this
      : WrappedCard(
          cardId: cardId,
          streamId: streamId,
          fieldId: fieldId,
          kicker: kicker,
          heroValue: heroValue,
          heroUnit: heroUnit,
          heroLabel: heroLabel,
          body: shareBody ?? body,
          rows: shareRows ?? rows,
          forScale: forScale,
          sourceLine: sourceLine,
          shareable: shareable,
        );

  factory WrappedCard.fromJson(Map<String, dynamic> json) {
    List<WrappedRow> parseRows(dynamic raw) {
      if (raw is! List) return const [];
      final out = <WrappedRow>[];
      for (final r in raw) {
        if (r is Map<String, dynamic>) out.add(WrappedRow.fromJson(r));
        if (out.length >= 4) break;
      }
      return out;
    }

    String? asNullableString(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return WrappedCard(
      cardId: json['cardId']?.toString() ?? '',
      streamId: json['streamId']?.toString() ?? '',
      fieldId: json['fieldId']?.toString() ?? 'g1',
      kicker: json['kicker']?.toString() ?? '',
      heroValue: json['heroValue']?.toString() ?? '',
      heroUnit: asNullableString(json['heroUnit']),
      heroLabel: json['heroLabel']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      rows: parseRows(json['rows']),
      forScale: asNullableString(json['forScale']),
      sourceLine: asNullableString(json['sourceLine']),
      shareable: json['shareable'] == true,
      shareBody: asNullableString(json['shareBody']),
      shareRows: json['shareRows'] == null
          ? null
          : parseRows(json['shareRows']),
    );
  }
}

/// The full deck payload (§9): one user's Wrapped for one year.
class WrappedPayload {
  final String userId;
  final int year;
  final int tier;
  final int generatedAtMs;
  final bool partial;
  final String windowStart;
  final String windowEnd;
  final List<WrappedCard> cards;

  const WrappedPayload({
    required this.userId,
    required this.year,
    required this.tier,
    required this.generatedAtMs,
    required this.partial,
    required this.windowStart,
    required this.windowEnd,
    required this.cards,
  });

  factory WrappedPayload.fromJson(Map<String, dynamic> json) {
    final cardsRaw = json['cards'];
    final cards = <WrappedCard>[];
    if (cardsRaw is List) {
      for (final c in cardsRaw) {
        if (c is Map<String, dynamic>) cards.add(WrappedCard.fromJson(c));
      }
    }
    int asInt(dynamic v, int fallback) {
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? fallback;
      return fallback;
    }

    return WrappedPayload(
      userId: json['userId']?.toString() ?? '',
      year: asInt(json['year'], 0),
      tier: asInt(json['tier'], 2),
      generatedAtMs: asInt(json['generatedAt'], 0),
      partial: json['partial'] == true,
      windowStart: json['windowStart']?.toString() ?? '',
      windowEnd: json['windowEnd']?.toString() ?? '',
      cards: cards,
    );
  }
}
