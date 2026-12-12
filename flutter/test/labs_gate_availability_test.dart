// Labs-for-everyone gate resolution (Dec 7, 2026).
//
// The Labs display gate used to read the pulled `dev_access` flag
// only — the dev-area flag — so Labs showed for dev accounts and
// nobody else. The split gives Labs its own pulled flag,
// `labs_access` (server default TRUE for every account). These tests
// pin the resolution rule:
//
//   * when the payload carries `labs_access` (top level or inside
//     `profile`, mirroring dev_access's two homes), it decides —
//     including FALSE over a dev_access TRUE (the dedicated flag
//     wins; the server resolves identically);
//   * when it is absent (an older server), the dev_access fallback
//     decides exactly as before the split;
//   * Settings' parsed flags resolve through the same rule
//     (enabledForProfile + SettingsProfileData.labsAccess tri-state).
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_document_classifier.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

void main() {
  tearDown(() {
    LabsGate.debugOverride = null;
    LabsGate.lastDecision = null;
    LabsAiGuard.accountGateOn = false;
  });

  group('enabledForPull: labs_access decides when present', () {
    test('A1: labs_access true + dev_access false → on (plain account)', () {
      expect(
        LabsGate.enabledForPull({'labs_access': true, 'dev_access': false}),
        isTrue,
      );
      expect(LabsGate.lastDecision!.on, isTrue);
    });

    test('A2: labs_access inside profile decides', () {
      expect(
        LabsGate.enabledForPull({
          'profile': {'labs_access': true, 'dev_access': false},
        }),
        isTrue,
      );
    });

    test('A3: labs_access false wins over dev_access true', () {
      expect(
        LabsGate.enabledForPull({'labs_access': false, 'dev_access': true}),
        isFalse,
      );
      expect(
        LabsGate.enabledForPull({
          'profile': {'labs_access': false, 'dev_access': true},
        }),
        isFalse,
      );
    });
  });

  group('enabledForPull: dev_access fallback when labs_access absent', () {
    test('A4: legacy payload shapes decide exactly as before', () {
      expect(LabsGate.enabledForPull({'dev_access': true}), isTrue);
      expect(LabsGate.enabledForPull({'dev_access': false}), isFalse);
      expect(
        LabsGate.enabledForPull({
          'profile': {'dev_access': true},
        }),
        isTrue,
      );
      expect(
        LabsGate.enabledForPull({
          'profile': {'dev_access': false},
        }),
        isFalse,
      );
      expect(LabsGate.enabledForPull(null), isFalse);
      expect(LabsGate.enabledForPull({}), isFalse);
    });
  });

  group('enabledForProfile: Settings flag resolution', () {
    test('A5: dedicated flag wins; null falls back to dev_access', () {
      expect(
        LabsGate.enabledForProfile(labsAccess: true, devAccess: false),
        isTrue,
      );
      expect(
        LabsGate.enabledForProfile(labsAccess: false, devAccess: true),
        isFalse,
      );
      expect(
        LabsGate.enabledForProfile(labsAccess: null, devAccess: true),
        isTrue,
      );
      expect(
        LabsGate.enabledForProfile(labsAccess: null, devAccess: false),
        isFalse,
      );
    });
  });

  group('SettingsProfileData labsAccess parsing', () {
    test('A6: tri-state from body/profile; absent → null', () {
      expect(
        SettingsProfileData.fromPull({'labs_access': true}).labsAccess,
        isTrue,
      );
      expect(
        SettingsProfileData.fromPull({
          'profile': {'labs_access': false},
        }).labsAccess,
        isFalse,
      );
      expect(
        SettingsProfileData.fromPull({'dev_access': true}).labsAccess,
        isNull,
      );
      expect(SettingsProfileData.fromPull(null).labsAccess, isNull);
    });
  });
}
