// One-time first-use AI consent (Dec 5, 2026) — app-side guards:
// the canonical body pin (the receipt's copy hash depends on the
// app showing exactly the server's text), the ship marker's runtime
// path, flag normalization (F-B4-2 app half), and the gate's
// behavior: no receipt → acceptance shown and nothing sent;
// decline → nothing accepted; accept → the receipt call fires once
// with the current copy version; withdrawal flips the Settings
// state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/ai_consent_api.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_gate.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_strings.dart';

class _FakeBackend extends TabsBackend {
  final List<({String method, String path, Map<String, dynamic>? body})>
  calls = [];
  final Map<String, Map<String, dynamic>> responses;

  _FakeBackend(this.responses);

  @override
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    calls.add((method: method, path: path, body: body));
    final response = responses['$method $path'];
    if (response == null) return (status: 404, body: null);
    return (status: 200, body: response);
  }
}

Map<String, dynamic> _statusJson(bool accepted) => {
  'accepted': accepted,
  'accepted_at': accepted ? '2026-12-06T05:30:00.000Z' : null,
  'copy_version': 'ai-consent-v1',
};

void main() {
  group('canonical consent body pin', () {
    test('six paragraphs, exact length and checksum of the server text', () {
      expect(AiConsentCopy.body.split('\n\n'), hasLength(6));
      // Computed from src/utils/aiConsentCopy.js CANONICAL_BODY —
      // the same text whose SHA-256 the server stores on receipts.
      expect(AiConsentCopy.body.length, 1666);
      var sum = 0;
      for (final unit in AiConsentCopy.body.codeUnits) {
        sum = (sum + unit) & 0xFFFFFFFF;
      }
      expect(sum, 152606);
    });

    test('accept sends the current copy version', () async {
      final backend = _FakeBackend({
        'POST /api/ai-consent/accept': _statusJson(true),
      });
      final api = LabsApi(backend: backend);
      final status = await api.acceptAiConsent();
      expect(status.accepted, isTrue);
      expect(backend.calls.single.body?['copy_version'], 'ai-consent-v1');
    });
  });

  group('consent gate marker (runtime path)', () {
    test('marker flows through the status object getter', () {
      final status = AiConsentStatus.fromJson(_statusJson(true))!;
      expect(status.marker, 'ai_consent_gate_v1');
      expect(status.recorded, isTrue);
      expect(status.toString(), contains('ai_consent_gate_v1'));
    });
  });

  group('flag normalization (F-B4-2 app half)', () {
    test('printed markers map into the LAB_FLAGS vocabulary', () {
      expect(normalizeLabsFlag('H'), 'high');
      expect(normalizeLabsFlag('L'), 'low');
      expect(normalizeLabsFlag('HH'), 'critical_high');
      expect(normalizeLabsFlag('LL'), 'critical_low');
      expect(normalizeLabsFlag('A'), 'abnormal');
      expect(normalizeLabsFlag('C'), 'critical');
      expect(normalizeLabsFlag('Critical High'), 'critical_high');
      expect(normalizeLabsFlag('high'), 'high');
    });

    test('anything unmappable sends none, never verbatim text', () {
      expect(normalizeLabsFlag(''), '');
      expect(normalizeLabsFlag('panic'), '');
      expect(normalizeLabsFlag('**'), '');
    });
  });

  group('acceptance screen', () {
    testWidgets('shows the terms; decline records nothing', (tester) async {
      final backend = _FakeBackend({});
      final api = LabsApi(backend: backend);
      bool? popped;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(builder: (_) => AiConsentScreen(api: api)),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(AiConsentCopy.title), findsWidgets);
      expect(find.text(AiConsentCopy.framing), findsOneWidget);
      await tester.scrollUntilVisible(find.text(AiConsentCopy.decline), 200);
      await tester.tap(find.text(AiConsentCopy.decline));
      await tester.pumpAndSettle();
      expect(find.text(AiConsentCopy.declined), findsOneWidget);
      expect(
        backend.calls.where((c) => c.path.contains('accept')),
        isEmpty,
        reason: 'declining must not record an acceptance',
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(popped, isFalse);
    });

    testWidgets('accept records the receipt and pops true', (tester) async {
      final backend = _FakeBackend({
        'POST /api/ai-consent/accept': _statusJson(true),
      });
      final api = LabsApi(backend: backend);
      bool? popped;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(builder: (_) => AiConsentScreen(api: api)),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text(AiConsentCopy.accept), 200);
      await tester.tap(find.text(AiConsentCopy.accept));
      await tester.pumpAndSettle();
      expect(popped, isTrue);
      expect(
        backend.calls.where((c) => c.path == '/api/ai-consent/accept'),
        hasLength(1),
      );
    });
  });

  group('settings AI section', () {
    testWidgets('not-accepted state offers the terms; accepted state '
        'offers withdrawal, and withdrawing flips the state', (
      tester,
    ) async {
      final backend = _FakeBackend({
        'GET /api/ai-consent': _statusJson(false),
        'POST /api/ai-consent/withdraw': _statusJson(false),
      });
      final api = LabsApi(backend: backend);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: AiConsentSettingsCard(api: api))),
      );
      await tester.pumpAndSettle();
      expect(find.text(AiConsentCopy.sectionTitle), findsOneWidget);
      expect(find.text(AiConsentCopy.notAccepted), findsOneWidget);
      expect(find.text(AiConsentCopy.reviewTerms), findsOneWidget);

      backend.responses['GET /api/ai-consent'] = _statusJson(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AiConsentSettingsCard(key: UniqueKey(), api: api),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Accepted on'), findsOneWidget);
      expect(find.text(AiConsentCopy.withdraw), findsOneWidget);
      await tester.tap(find.text(AiConsentCopy.withdraw));
      await tester.pumpAndSettle();
      expect(find.text(AiConsentCopy.withdrawBody), findsOneWidget);
      await tester.tap(
        find.widgetWithText(TextButton, AiConsentCopy.withdraw),
      );
      await tester.pumpAndSettle();
      expect(
        backend.calls.where((c) => c.path == '/api/ai-consent/withdraw'),
        hasLength(1),
      );
      expect(find.text(AiConsentCopy.notAccepted), findsOneWidget);
    });
  });
}
