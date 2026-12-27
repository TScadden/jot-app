import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';

import 'settings_r29_test.dart' as r29;
import 'settings_r30_google_test.dart' as r30g;
import 'settings_r51_connstate_test.dart' as r51;

/// Connected Apps HEALTH SOURCES tiles (Dec 27, 2026).
///
/// The first tiles treated a live Health Connect grant as evidence for
/// every tracker, so all six read "Sharing through the hub" — Tyson saw
/// an Oura, a Garmin, a Galaxy Watch and a Withings scale he has never
/// owned. A tile may only claim a source when Health Connect has recent
/// data written by THAT source.
class _EvidenceHc extends r51.FakeHCService {
  _EvidenceHc(super.status, {required this.evidence});

  /// Keyed by `HealthPickerSource.name`.
  final Map<String, RecentTrackerEvidence> evidence;
  final List<String> asked = [];

  @override
  Future<bool> hasBackgroundAccess() async => false;

  @override
  Future<RecentTrackerEvidence> readRecentTrackerEvidence(
      String sourceKey) async {
    asked.add(sourceKey);
    return evidence[sourceKey] ?? RecentTrackerEvidence.noData;
  }
}

Future<_EvidenceHc> _open(
  WidgetTester tester, {
  required HealthConnectStatus status,
  required Map<String, RecentTrackerEvidence> evidence,
}) async {
  final backend = r30g.LinkBackend()..pullBody = r29.pull();
  final hc = _EvidenceHc(status, evidence: evidence);
  await r51.pumpSettings(tester, backend: backend, map: {}, hc: hc);
  await r51.openConnectedApps(tester);
  // The per-source reads are started unawaited after the grant
  // snapshot lands, so settle once more for their setStates.
  await tester.pumpAndSettle();
  return hc;
}

void main() {
  group('Health source tiles claim only what the source itself wrote', () {
    testWidgets('a granted hub alone never turns a tracker tile green',
        (tester) async {
      final hc = await _open(
        tester,
        status: HealthConnectStatus.connected,
        evidence: {'googleHealth': RecentTrackerEvidence.detected},
      );

      // The one source with data says so; the other four do not.
      expect(find.text('Sending data'), findsOneWidget);
      expect(find.text('Sharing through the hub'), findsNothing);
      expect(find.text('No data yet'), findsNWidgets(4));
      // The phone hub has its own tile and is not asked.
      expect(hc.asked, isNot(contains('phone')));
      expect(hc.asked,
          containsAll(['googleHealth', 'oura', 'garmin', 'galaxy', 'withings']));
    });

    testWidgets('an unverifiable source offers setup, claims nothing',
        (tester) async {
      await _open(
        tester,
        status: HealthConnectStatus.connected,
        evidence: {
          for (final k in ['googleHealth', 'oura', 'garmin', 'galaxy',
            'withings'])
            k: RecentTrackerEvidence.unverified,
        },
      );

      expect(find.text('Set up'), findsNWidgets(5));
      expect(find.text('Sending data'), findsNothing);
      expect(find.text('No data yet'), findsNothing);
    });

    testWidgets('no grant: nothing is asked and every tracker says Set up',
        (tester) async {
      final hc = await _open(
        tester,
        status: HealthConnectStatus.notConnected,
        evidence: {'oura': RecentTrackerEvidence.detected},
      );

      expect(hc.asked, isEmpty);
      expect(find.text('Set up'), findsNWidgets(5));
      expect(find.text('Sending data'), findsNothing);
    });
  });
}
