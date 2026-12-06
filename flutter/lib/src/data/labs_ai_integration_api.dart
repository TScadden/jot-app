/// Labs AI Integration — client for the integration surfaces on
/// jot-server `/api/labs` (SPEC §3b/§3c/§3d):
/// - GET  /api/labs/ai-features            (surface gates)
/// - GET  /api/labs/mcp-grants             (the owner's grant list)
/// - GET  /api/labs/mcp-grants/lookup?tag= (pre-add resolution)
/// - POST /api/labs/mcp-grants             (add = activate, 201)
/// - DELETE /api/labs/mcp-grants/:id       (revoke)
/// - POST /api/labs/results/:id/about      (§3d explanation)
///
/// Built as an extension on [LabsApi] (the ai_consent_api.dart
/// pattern): every call goes through
/// [TabsBackend.labsJsonRequest], the shared 401 → refresh →
/// retry-once path. Failures surface as [LabsIntegrationException]
/// carrying the server's machine CODE and its plain error text —
/// never a payload, never a lab value (SPEC §7 telemetry rule).
library;

import 'package:tabs_lab/src/data/labs_api.dart';

/// A failed integration call: the HTTP [status] when one was
/// received, the server's machine [code] when it sent one, and
/// the server's plain [serverMessage] when it sent one (the
/// lookup errors PERSON_NOT_FOUND / SELF_GRANT are shown to the
/// owner with the server's own text — Juno ruled no string for
/// them).
class LabsIntegrationException implements Exception {
  final int? status;
  final String code;
  final String? serverMessage;
  const LabsIntegrationException({
    this.status,
    required this.code,
    this.serverMessage,
  });

  @override
  String toString() => 'LabsIntegrationException($code)';
}

/// GET /api/labs/ai-features — which integration surfaces are
/// live for this account. Flag state only; the per-surface
/// gates are still enforced server-side on every call.
class LabsAiFeatures {
  final bool coachContext;
  final bool aboutTest;
  final bool mcpDelegates;
  const LabsAiFeatures({
    this.coachContext = false,
    this.aboutTest = false,
    this.mcpDelegates = false,
  });

  static const none = LabsAiFeatures();

  factory LabsAiFeatures.fromJson(Map<String, dynamic> j) =>
      LabsAiFeatures(
        coachContext: j['coach_context'] == true,
        aboutTest: j['about_test'] == true,
        mcpDelegates: j['mcp_delegates'] == true,
      );
}

/// One MCP grant row (GET /api/labs/mcp-grants). [lastPulledAt]
/// is the recorded last completed pull (ISO timestamp), null
/// when the delegate has never pulled — the I-19 line is then
/// omitted entirely (no "never" variant is approved).
class McpGrant {
  final String delegateUserId;
  final String? delegateTag;
  final String? delegateName;
  final String status;
  final int version;
  final String? createdAt;
  final String? updatedAt;
  final String? lastPulledAt;
  const McpGrant({
    required this.delegateUserId,
    this.delegateTag,
    this.delegateName,
    required this.status,
    this.version = 0,
    this.createdAt,
    this.updatedAt,
    this.lastPulledAt,
  });

  bool get isActive => status == 'active';

  /// The name the Juno strings name: the delegate's verified
  /// display name, falling back to their tag.
  String get displayName {
    final n = delegateName;
    if (n != null && n.isNotEmpty) return n;
    return delegateTag ?? '';
  }

  static McpGrant? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = '${raw['delegate_user_id'] ?? ''}';
    if (id.isEmpty) return null;
    String? str(dynamic v) => v is String && v.isNotEmpty ? v : null;
    return McpGrant(
      delegateUserId: id,
      delegateTag: str(raw['delegate_tag']),
      delegateName: str(raw['delegate_name']),
      status: '${raw['status'] ?? ''}',
      version: raw['version'] is num ? (raw['version'] as num).toInt() : 0,
      createdAt: str(raw['created_at']),
      updatedAt: str(raw['updated_at']),
      lastPulledAt: str(raw['last_pulled_at']),
    );
  }

  @override
  String toString() => 'McpGrant($delegateUserId, status: $status)';
}

/// The pre-add lookup result (GET /api/labs/mcp-grants/lookup):
/// the person the owner is about to name, resolved BEFORE any
/// grant exists so the I-20 disclosure can name them pre-tap.
class McpGrantLookup {
  final String tag;
  final String? name;
  const McpGrantLookup({required this.tag, this.name});

  /// Display name with the same fallback as [McpGrant].
  String get displayName {
    final n = name;
    if (n != null && n.isNotEmpty) return n;
    return tag;
  }

  static McpGrantLookup? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final tag = '${raw['tag'] ?? ''}';
    if (tag.isEmpty) return null;
    final name = raw['name'];
    return McpGrantLookup(
      tag: tag,
      name: name is String && name.isNotEmpty ? name : null,
    );
  }
}

/// The restated block of an About response: the user's own
/// result rendered SERVER-side from the stored parse (never
/// model output). Optional fields stay null when the stored
/// row carries none — the surface prints only what exists.
class AboutRestated {
  final String analyteName;
  final String resultLiteral;
  final String? units;
  final String? flag;
  final String? referenceInterval;
  final String? source;
  final String? drawDate;
  final String? reportedDate;
  const AboutRestated({
    required this.analyteName,
    required this.resultLiteral,
    this.units,
    this.flag,
    this.referenceInterval,
    this.source,
    this.drawDate,
    this.reportedDate,
  });

  static AboutRestated? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    String? str(dynamic v) => v is String && v.isNotEmpty ? v : null;
    final analyte = str(raw['analyte_name']);
    final literal = str(raw['result_literal']);
    if (analyte == null || literal == null) return null;
    return AboutRestated(
      analyteName: analyte,
      resultLiteral: literal,
      units: str(raw['units']),
      flag: str(raw['flag']),
      referenceInterval: str(raw['reference_interval']),
      source: str(raw['source']),
      drawDate: str(raw['draw_date']),
      reportedDate: str(raw['reported_date']),
    );
  }
}

/// One §3d About explanation (POST /api/labs/results/:id/about,
/// 200 shape). The framing and headings are Juno's I-30…I-35,
/// server-rendered; the client renders the payload, it does
/// not compose explanation text of its own.
class AboutTestExplanation {
  final String intro;
  final String disclaimer;
  final String notMeaning;
  final String restatedHeading;
  final String educationHeading;
  final String questionsHeading;
  final AboutRestated restated;
  final String education;
  final List<String> questions;
  final String closing;
  final String model;
  final String promptVersion;
  const AboutTestExplanation({
    required this.intro,
    required this.disclaimer,
    required this.notMeaning,
    required this.restatedHeading,
    required this.educationHeading,
    required this.questionsHeading,
    required this.restated,
    required this.education,
    required this.questions,
    required this.closing,
    this.model = '',
    this.promptVersion = '',
  });

  /// A malformed 200 body is a failure like any other: the
  /// surface shows I-29 and nothing else, so this returns null
  /// rather than a partial explanation.
  static AboutTestExplanation? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final framing = raw['framing'];
    final headings = raw['headings'];
    if (framing is! Map || headings is! Map) return null;
    String req(Map m, String k) {
      final v = m[k];
      return v is String ? v : '';
    }

    final restated = AboutRestated.fromJson(raw['restated']);
    final education = raw['education'];
    final closing = raw['closing'];
    final questionsRaw = raw['questions'];
    if (restated == null ||
        education is! String ||
        education.isEmpty ||
        closing is! String ||
        questionsRaw is! List) {
      return null;
    }
    final intro = req(framing, 'intro');
    final disclaimer = req(framing, 'disclaimer');
    final notMeaning = req(framing, 'not_meaning');
    final restatedHeading = req(headings, 'restated');
    final educationHeading = req(headings, 'education');
    final questionsHeading = req(headings, 'questions');
    if (intro.isEmpty ||
        disclaimer.isEmpty ||
        notMeaning.isEmpty ||
        restatedHeading.isEmpty ||
        educationHeading.isEmpty ||
        questionsHeading.isEmpty ||
        closing.isEmpty) {
      return null;
    }
    return AboutTestExplanation(
      intro: intro,
      disclaimer: disclaimer,
      notMeaning: notMeaning,
      restatedHeading: restatedHeading,
      educationHeading: educationHeading,
      questionsHeading: questionsHeading,
      restated: restated,
      education: education,
      questions: [
        for (final q in questionsRaw)
          if (q is String && q.isNotEmpty) q,
      ],
      closing: closing,
      model: raw['model'] is String ? raw['model'] as String : '',
      promptVersion:
          raw['prompt_version'] is String ? raw['prompt_version'] as String : '',
    );
  }
}

extension LabsAiIntegrationApi on LabsApi {
  Future<({int status, Map<String, dynamic>? body})> _integrationCall(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final res = await backend.labsJsonRequest(method, path, body: body);
    if (res == null) {
      throw const LabsIntegrationException(code: 'NO_SESSION_OR_NETWORK');
    }
    return res;
  }

  LabsIntegrationException _errorFor(
      ({int status, Map<String, dynamic>? body}) res) {
    final code = res.body?['code'];
    final error = res.body?['error'];
    return LabsIntegrationException(
      status: res.status,
      code: code is String && code.isNotEmpty ? code : 'SERVER',
      serverMessage: error is String && error.isNotEmpty ? error : null,
    );
  }

  /// The surface gates for this account. Fail-closed: any
  /// failure reads as every surface off (the surfaces stay
  /// hidden rather than guessing).
  Future<LabsAiFeatures> aiFeatures() async {
    try {
      final res = await backend.labsJsonRequest('GET', '/api/labs/ai-features');
      if (res == null || res.status != 200 || res.body == null) {
        return LabsAiFeatures.none;
      }
      return LabsAiFeatures.fromJson(res.body!);
    } catch (_) {
      return LabsAiFeatures.none;
    }
  }

  /// The owner's MCP grant list (server order preserved).
  Future<List<McpGrant>> mcpGrants() async {
    final res = await _integrationCall('GET', '/api/labs/mcp-grants');
    if (res.status != 200) throw _errorFor(res);
    final raw = res.body?['grants'];
    if (raw is! List) {
      throw const LabsIntegrationException(code: 'BAD_RESPONSE');
    }
    final out = <McpGrant>[];
    for (final g in raw) {
      final grant = McpGrant.fromJson(g);
      if (grant != null) out.add(grant);
    }
    return out;
  }

  /// Resolves a tag to a person BEFORE any grant exists.
  /// PERSON_NOT_FOUND / SELF_GRANT surface with the server's
  /// own error text (Juno ruled no string for these).
  Future<McpGrantLookup> lookupMcpGrant(String tag) async {
    final res = await _integrationCall(
      'GET',
      '/api/labs/mcp-grants/lookup?tag=${Uri.encodeQueryComponent(tag)}',
    );
    if (res.status != 200) throw _errorFor(res);
    final lookup = McpGrantLookup.fromJson(res.body);
    if (lookup == null) {
      throw const LabsIntegrationException(code: 'BAD_RESPONSE');
    }
    return lookup;
  }

  /// Adds a person by tag — adding IS the activation: the grant
  /// is created ACTIVE (201 { grant }).
  Future<McpGrant> addMcpGrant(String tag) async {
    final res = await _integrationCall(
      'POST',
      '/api/labs/mcp-grants',
      body: {'tag': tag},
    );
    if (res.status != 200 && res.status != 201) throw _errorFor(res);
    final grant = McpGrant.fromJson(res.body?['grant']);
    if (grant == null) {
      throw const LabsIntegrationException(code: 'BAD_RESPONSE');
    }
    return grant;
  }

  /// Revokes one grant by delegate user id. Takes effect at the
  /// server commit; the caller re-reads the list to render the
  /// confirmed state.
  Future<void> revokeMcpGrant(String delegateUserId) async {
    final res = await _integrationCall(
      'DELETE',
      '/api/labs/mcp-grants/${Uri.encodeComponent(delegateUserId)}',
    );
    if (res.status != 200) throw _errorFor(res);
  }

  /// One §3d explanation for one confirmed result. A 403
  /// carries code AI_CONSENT_REQUIRED (the caller routes it
  /// through the AI consent gate and retries once); every other
  /// failure — 503 ABOUT_UNAVAILABLE, 404 (flag off), network —
  /// is terminal for the tap and the surface shows I-29 only.
  Future<AboutTestExplanation> aboutTest(String resultId) async {
    final res = await _integrationCall(
      'POST',
      '/api/labs/results/${Uri.encodeComponent(resultId)}/about',
    );
    if (res.status != 200) throw _errorFor(res);
    final explanation = AboutTestExplanation.fromJson(res.body);
    if (explanation == null) {
      throw const LabsIntegrationException(
          status: 200, code: 'ABOUT_UNAVAILABLE');
    }
    return explanation;
  }
}
