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

const kWrappedNavy = Color(0xFF080E1A);

/// The Dec 12, 2026 founder rulings set the design of record to the
/// carousel swirl on Tabs deep navy across all fields. The two assets
/// preserve the cover and topic framings of the same purple artwork.
class WrappedSwirl {
  const WrappedSwirl._();

  Color get baseColor => kWrappedNavy;
  String get coverAsset => 'assets/wrapped/swirl_cover.webp';
  String get topicAsset => 'assets/wrapped/swirl_topic.webp';
}

/// Field ids remain part of the server payload and identify topic glyphs.
class WrappedField {
  final String id;

  const WrappedField(this.id);

  WrappedSwirl get swirl => const WrappedSwirl._();
  Color get textColor => const Color(0xFFF5F0E6);
}

const Map<String, WrappedField> kWrappedFields = {
  'g1': WrappedField('g1'),
  'g2': WrappedField('g2'),
  'g3': WrappedField('g3'),
  'g4': WrappedField('g4'),
  'g5': WrappedField('g5'),
  'g6': WrappedField('g6'),
  'g7': WrappedField('g7'),
  'g8': WrappedField('g8'),
  'g9': WrappedField('g9'),
  'g10': WrappedField('g10'),
  'g11': WrappedField('g11'),
  'g12': WrappedField('g12'),
  'g13': WrappedField('g13'),
  'g14': WrappedField('g14'),
  'g15': WrappedField('g15'),
  'g16': WrappedField('g16'),
  'g17': WrappedField('g17'),
  'g18': WrappedField('g18'),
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

  /// Optional comparison copy, carried inline on the topic face.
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
  /// mined cards (J-3 count-only form), plus the clinical deck cards
  /// (server-provided counts-only share rows may omit private details).
  /// A populated share variant is a hard precondition of sharing.
  bool get requiresShareVariant =>
      cardId == 'regimen' ||
      cardId.startsWith('mined_') ||
      WrappedClinicalCoverage.isClinical(this);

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
      shareable &&
      WrappedClinicalCoverage.matchesField(this) &&
      (!requiresShareVariant || hasCompleteShareVariant) &&
      (!WrappedClinicalCoverage.isClinical(this) ||
          (shareBody?.trim().isNotEmpty == true &&
              shareRows?.every(
                    (row) =>
                        row.label.trim().isNotEmpty &&
                        row.value.trim().isNotEmpty,
                  ) ==
                  true));

  /// The card as it renders on a SHARED image: share-variant fields
  /// substituted where the payload carries them, everything else
  /// identical. The app never edits the content itself (D-3).
  WrappedCard get shareVariant {
    // Clinical cards have a separate privacy-approved face. Even a caller
    // bypassing the share-button guard must never receive an in-app fallback.
    if (WrappedClinicalCoverage.isClinical(this) && !isShareable) {
      return WrappedCard(
        cardId: cardId,
        streamId: streamId,
        fieldId: fieldId,
        kicker: '',
        heroValue: '',
        heroLabel: '',
        body: '',
      );
    }
    return !hasShareVariant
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
  }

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
/// Counts-only coverage carried by the generated clinical deck, never
/// inferred from local records or MCP preview totals.
class WrappedClinicalCoverage {
  final String? clinicalStatus;
  final String? labsStatus;
  final int? eventsOnRecord;
  final int? reportsOnRecord;
  final int? loggedEventsInWindow;
  final int? visitEventsInWindow;
  final String? firstEventDate;
  final String? lastEventDate;
  final String? firstLabDate;
  final String? lastLabDate;

  const WrappedClinicalCoverage({
    this.clinicalStatus,
    this.labsStatus,
    this.eventsOnRecord,
    this.reportsOnRecord,
    this.loggedEventsInWindow,
    this.visitEventsInWindow,
    this.firstEventDate,
    this.lastEventDate,
    this.firstLabDate,
    this.lastLabDate,
  });

  static WrappedClinicalCoverage? parse(Object? raw) {
    if (raw is! Map) return null;
    final events = raw['clinical_events'];
    final labs = raw['labs_insights'];
    int? count(Object? value) => value is int && value >= 0 ? value : null;
    String? date(Object? value) =>
        value is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)
        ? value
        : null;
    String? status(Object? value) =>
        value == 'confirmed' || value == 'unavailable' ? value as String : null;
    return WrappedClinicalCoverage(
      clinicalStatus: events is Map ? status(events['status']) : null,
      labsStatus: labs is Map ? status(labs['status']) : null,
      eventsOnRecord: events is Map ? count(events['events_on_record']) : null,
      reportsOnRecord: labs is Map ? count(labs['reports_on_record']) : null,
      loggedEventsInWindow: count(raw['logged_events_in_window']),
      visitEventsInWindow: count(raw['visit_events_in_window']),
      firstEventDate: events is Map ? date(events['first_event_date']) : null,
      lastEventDate: events is Map ? date(events['last_event_date']) : null,
      firstLabDate: labs is Map ? date(labs['first_lab_date']) : null,
      lastLabDate: labs is Map ? date(labs['last_lab_date']) : null,
    );
  }

  static const clinicalCardFields = {
    'labs_enhanced': 'g15',
    'healthcare_visits': 'g16',
    'imaging': 'g17',
    'appointment_rhythm': 'g18',
  };

  static bool isClinical(WrappedCard card) =>
      clinicalCardFields.containsKey(card.cardId) ||
      clinicalCardFields.containsValue(card.fieldId);

  static bool matchesField(WrappedCard card) =>
      !isClinical(card) || clinicalCardFields[card.cardId] == card.fieldId;

  bool permits(WrappedCard card) {
    if (!matchesField(card)) return false;
    final headline = int.tryParse(card.heroValue.replaceAll(',', ''));
    if (headline == null || headline <= 0) return false;
    if (card.cardId == 'labs_enhanced') {
      return labsStatus == 'confirmed' && (reportsOnRecord ?? 0) > 0;
    }
    if (clinicalStatus != 'confirmed') return false;
    if (card.cardId == 'healthcare_visits' && (visitEventsInWindow ?? 0) <= 0) {
      return false;
    }
    return (loggedEventsInWindow ?? 0) > 0;
  }
}

class WrappedPayload {
  final String userId;
  final int year;
  final int tier;
  final int generatedAtMs;
  final bool partial;
  final String windowStart;
  final String windowEnd;
  final List<WrappedCard> cards;
  final String? videoUrl;
  final DateTime? videoExpiresAt;
  final WrappedClinicalCoverage? clinicalCoverage;


  const WrappedPayload({
    required this.userId,
    required this.year,
    required this.tier,
    required this.generatedAtMs,
    required this.partial,
    required this.windowStart,
    required this.windowEnd,
    required this.cards,
    this.videoUrl,
    this.videoExpiresAt,
    this.clinicalCoverage,

  });

  static const closingPlaceholderRows = [
    WrappedRow(label: 'entries logged', value: '—'),
    WrappedRow(label: 'longest streak', value: '—'),
    WrappedRow(label: 'heart spikes', value: '—'),
    WrappedRow(label: 'hours slept', value: '—'),
  ];

  /// Older decks send an empty closing row list. Fill the four summary
  /// tiles from the counts already available on their shareable faces.
  List<WrappedRow> get closingSummaryRows {
    final faces = {
      for (final card in cards)
        if (card.isShareable) card.streamId: card.shareVariant,
    };
    String? rowValue(String stream, String label) {
      for (final row in faces[stream]?.rows ?? const <WrappedRow>[]) {
        if (row.label == label) return row.value;
      }
      return null;
    }

    final integer = RegExp(r'^\d[\d,]*$');
    final days = RegExp(r'^(\d[\d,]*) days?$');
    final hours = RegExp(r'^(\d[\d,]*(?:\.\d+)?) hours across\b');
    final logs = faces['logs']?.heroValue ?? rowValue('framing', 'Log entries');
    final heart = faces['heart']?.heroValue;
    final streak = days
        .firstMatch(rowValue('streaks', 'Best streak') ?? '')
        ?.group(1);
    final sleep = faces['sleep'];
    // The legacy sleep hero is in full days. Its ruled body opens with
    // the exact total hours, which avoids rounding up a tile from days.
    final sleepHours = hours.firstMatch(sleep?.body ?? '')?.group(1);
    final values = [
      logs != null && integer.hasMatch(logs) ? logs : null,
      streak,
      heart != null && integer.hasMatch(heart) ? heart : null,
      sleepHours,
    ];
    return [
      for (final (index, row) in closingPlaceholderRows.indexed)
        WrappedRow(label: row.label, value: values[index] ?? row.value),
    ];
  }

  factory WrappedPayload.fromJson(Map<String, dynamic> json) {
    final coverage = WrappedClinicalCoverage.parse(json['clinicalCoverage']);
    final cardsRaw = json['cards'];
    final cards = <WrappedCard>[];
    if (cardsRaw is List) {
      for (final c in cardsRaw) {
        if (c is Map<String, dynamic>) {
          final card = WrappedCard.fromJson(c);
          if (!WrappedClinicalCoverage.isClinical(card) ||
              coverage?.permits(card) == true) {
            cards.add(card);
          }
        }
      }
    }
    int asInt(dynamic v, int fallback) {
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? fallback;
      return fallback;
    }

    String? asNullableString(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    DateTime? asNullableDateTime(dynamic v) {
      if (v is num) {
        return DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true);
      }
      if (v is String && v.isNotEmpty) {
        return DateTime.tryParse(v);
      }
      return null;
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
      videoUrl: asNullableString(json['videoUrl'] ?? json['videoDownloadUrl']),
      videoExpiresAt: asNullableDateTime(json['videoExpiresAt']),
      clinicalCoverage: coverage,

    );
  }
}
