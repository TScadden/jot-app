// Labs ship-marker guard (MARKER FIX, Dec 4, 2026).
//
// The VC 100235 AAB contained the Labs feature but NOT the
// `labs_feature_v1` marker string (0 hits on every ABI): the
// marker was a top-level const whose only use was the
// compile-time-known `labsFeatureMarker.isNotEmpty` in
// LabsGate._decide, so AOT const-folded it away. The fix mirrors
// the surviving `hr_chunked_read_v1` pattern (see
// intraday_chunked_read_test.dart): the const is returned through
// an instance getter (LabsGateDecision.marker) on a runtime object
// created by the gate's decision path, with the marker also
// interpolated in that object's toString().
//
// These tests pin that runtime path: if a future refactor routes
// the gate back to a direct const reference, drops the decision
// object from _decide, or changes the marker string, they fail —
// the binary marker gate must never silently regress again.
// (Unit tests cannot grep libapp.so; the shipped-binary marker
// gate in the ship lane remains the binary-level check.)
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_document_classifier.dart';

void main() {
  group('labs ship marker (runtime path, not const-folded)', () {
    tearDown(() {
      LabsGate.debugOverride = null;
      LabsGate.lastDecision = null;
      LabsAiGuard.debugEnabledOverride = null;
      LabsAiGuard.accountGateOn = false;
    });

    test('marker: labs_feature_v1 is the feature marker', () {
      expect(labsFeatureMarker, 'labs_feature_v1');
      const decision = LabsGateDecision(devAccess: true);
      expect(decision.marker, 'labs_feature_v1');
      expect(decision.marker, labsFeatureMarker);
    });

    test('decision: marker flows through the runtime getter into '
        'on and toString, with pre-fix decision semantics', () {
      const onDecision = LabsGateDecision(devAccess: true);
      expect(onDecision.on, isTrue);
      expect(onDecision.toString(), contains('labs_feature_v1'));
      expect(onDecision.toString(), contains('devAccess=true'));
      expect(onDecision.toString(), contains('on=true'));

      const offDecision = LabsGateDecision(devAccess: false);
      expect(offDecision.on, isFalse);
      expect(offDecision.toString(), contains('labs_feature_v1'));
      expect(offDecision.toString(), contains('on=false'));
    });

    test('gate path: every LabsGate decision records a decision '
        'carrying the marker, and the guard state still follows', () {
      // No decision has been recorded yet in this test.
      LabsGate.lastDecision = null;

      expect(LabsGate.enabledForDevAccess(true), isTrue);
      final onDecision = LabsGate.lastDecision;
      expect(onDecision, isNotNull);
      expect(onDecision!.marker, 'labs_feature_v1');
      expect(onDecision.devAccess, isTrue);
      expect(onDecision.on, isTrue);
      expect(onDecision.toString(), contains('labs_feature_v1'));
      expect(LabsAiGuard.accountGateOn, isTrue);

      expect(LabsGate.enabledForDevAccess(false), isFalse);
      final offDecision = LabsGate.lastDecision;
      expect(offDecision, isNotNull);
      expect(offDecision, isNot(same(onDecision)));
      expect(offDecision!.marker, 'labs_feature_v1');
      expect(offDecision.devAccess, isFalse);
      expect(offDecision.on, isFalse);
      expect(LabsAiGuard.accountGateOn, isFalse);

      // The pull entry points reach the same decision path.
      expect(LabsGate.enabledForPull({'dev_access': true}), isTrue);
      expect(LabsGate.lastDecision!.marker, 'labs_feature_v1');
      expect(LabsGate.lastDecision!.on, isTrue);
      expect(LabsGate.enabledForPull(null), isFalse);
      expect(LabsGate.lastDecision!.marker, 'labs_feature_v1');
      expect(LabsGate.lastDecision!.on, isFalse);
    });
  });

  group('labs sharing defaults ship marker', () {
    test('marker: labs_sharing_defaults_v1 is the sharing defaults marker', () {
      expect(labsSharingDefaultsMarker, 'labs_sharing_defaults_v1');
    });

    // The bulk methods in labs_api.dart construct and record the decision on
    // success. The ship lane's binary marker gate checks the built libapp.so.
    test('decision: marker flows through the runtime getter into toString', () {
      const decision = LabsSharingDecision(
        channel: 'include_in_reports',
        enabled: true,
        affected: 3,
      );
      expect(decision.marker, labsSharingDefaultsMarker);
      // The live bulk-call path consumes this getter (PR #248 shape);
      // it is what keeps the marker string in the shipped binary.
      expect(decision.recorded, isTrue);
      expect(decision.toString(), contains('labs_sharing_defaults_v1'));
      expect(decision.toString(), contains('channel=include_in_reports'));
      expect(decision.toString(), contains('enabled=true'));
      expect(decision.toString(), contains('affected=3'));
    });
  });
}
