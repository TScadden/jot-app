// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

/// Ship marker for the Labs AI intake fallback package. Returned
/// through the [LabsAiOutcome.marker] instance getter on a runtime
/// object the live intake path creates, and consumed by
/// `LabsAiApi.uploadAiIntake` before it returns — never a bare const
/// reference, which AOT const-folds away (the labs_feature_v1
/// zero-hit lesson).
const String labsAiFallbackMarker = 'labs_ai_fallback_v1';

enum LabsAiEntry {
  labsImport('labs-import'),
  coachUpload('coach-upload');

  const LabsAiEntry(this.wire);
  final String wire;
}

/// The intake availability read: feature on/off plus whether the
/// caller still owes the one-time AI acceptance (Dec 5, 2026).
class LabsAiAvailability {
  final bool available;
  final bool consentRequired;

  const LabsAiAvailability({
    required this.available,
    required this.consentRequired,
  });
}

/// F-B4-2 (app half): normalize a printed flag marker to the
/// deterministic LAB_FLAGS vocabulary before confirm — the server
/// refuses any non-empty flag outside it. Printed short forms map
/// to their vocabulary word; a marker with no vocabulary equivalent
/// sends none (empty), never the verbatim printed text.
String normalizeLabsFlag(String printed) {
  final t = printed.trim().toLowerCase().replaceAll(' ', '_');
  if (t.isEmpty) return '';
  const vocabulary = {
    'high',
    'low',
    'abnormal',
    'critical_high',
    'critical_low',
    'critical',
  };
  if (vocabulary.contains(t)) return t;
  return switch (t) {
    'h' => 'high',
    'l' => 'low',
    'hh' => 'critical_high',
    'll' => 'critical_low',
    'a' => 'abnormal',
    'c' => 'critical',
    _ => '',
  };
}

class LabsAiAnchor {
  final int page;
  final List<double> box;
  final String snippet;

  LabsAiAnchor.fromJson(Map<String, dynamic> json)
    : page = json['page'] as int,
      box = List.unmodifiable(
        (json['region_bbox'] as List).map((value) => (value as num).toDouble()),
      ),
      snippet = json['source_text_snippet'] as String;
}

class LabsAiUnreadable {
  final String panel;
  final String analyte;
  final LabsAiAnchor anchor;

  LabsAiUnreadable.fromJson(Map<String, dynamic> json)
    : panel = json['panel'] as String,
      analyte = json['analyte'] as String,
      anchor = LabsAiAnchor.fromJson(
        json['source_anchor'] as Map<String, dynamic>,
      );
}

enum LabsAiField {
  panel('panel'),
  analyte('analyte'),
  result('result_text'),
  units('units'),
  flag('flag'),
  range('reference_range'),
  reportDate('report_date');

  const LabsAiField(this.wire);
  final String wire;
}

class LabsAiCandidate {
  final int id;
  final Map<LabsAiField, String> fields;
  final LabsAiAnchor anchor;

  LabsAiCandidate.fromJson(Map<String, dynamic> json)
    : id = json['row_id'] as int,
      fields = Map.unmodifiable({
        for (final field in LabsAiField.values)
          field: json[field.wire] as String,
      }),
      anchor = LabsAiAnchor.fromJson(
        json['source_anchor'] as Map<String, dynamic>,
      );

  Map<String, dynamic> verifiedJson(
    Map<LabsAiField, String> verifiedFields,
  ) => {
    'row_id': id,
    'verified': true,
    for (final field in LabsAiField.values)
      field.wire: field == LabsAiField.flag
          ? normalizeLabsFlag(verifiedFields[field] ?? '')
          : verifiedFields[field],
  };
}

class LabsAiOutcome {
  final String documentType;
  final String route;
  final String explanationId;
  final String? attemptId;
  final List<LabsAiCandidate> rows;
  final List<LabsAiUnreadable> unreadable;

  /// The package ship marker, via this runtime getter (see
  /// [labsAiFallbackMarker]).
  String get marker => labsAiFallbackMarker;

  @override
  String toString() =>
      'LabsAiOutcome($documentType, $route, $explanationId, $marker)';

  LabsAiOutcome.fromJson(Map<String, dynamic> json)
    : documentType = json['document_type'] as String,
      route = json['route'] as String,
      explanationId = json['explanation_id'] as String,
      attemptId = json['attempt_id'] as String?,
      rows = List.unmodifiable(
        ((json['preview']?['rows'] as List?) ?? const []).map(
          (row) => LabsAiCandidate.fromJson(row as Map<String, dynamic>),
        ),
      ),
      unreadable = List.unmodifiable(
        ((json['preview']?['declared_unreadable'] as List?) ?? const []).map(
          (row) => LabsAiUnreadable.fromJson(row as Map<String, dynamic>),
        ),
      );
}

class LabsAiProvenance {
  final String modelId;
  final String modelVersion;
  final String route;
  final String promptTemplateVersion;
  final String label;

  const LabsAiProvenance({
    required this.modelId,
    required this.modelVersion,
    required this.route,
    required this.promptTemplateVersion,
    required this.label,
  });

  static LabsAiProvenance? fromJson(Object? raw) {
    if (raw is! Map ||
        raw['model_id'] is! String ||
        raw['model_version'] is! String ||
        raw['route'] is! String ||
        raw['prompt_template_version'] is! String ||
        raw['label'] is! String) {
      return null;
    }
    return LabsAiProvenance(
      modelId: raw['model_id'] as String,
      modelVersion: raw['model_version'] as String,
      route: raw['route'] as String,
      promptTemplateVersion: raw['prompt_template_version'] as String,
      label: raw['label'] as String,
    );
  }
}
