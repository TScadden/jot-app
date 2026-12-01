import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';

import 'settings_r29_test.dart' as r29;
import 'settings_r30_google_test.dart' as r30g;
import 'settings_r51_connstate_test.dart' as r51;

/// Daily Score background Settings card — Juno-final copy
/// (correction round):
///
/// - MF-7 OFF body (grant known absent): the enablement copy
///   with the exact Health Connect settings path, and NO claim
///   that background Health Connect checking works on device
///   today; the `Open Health Connect Settings` button shows.
/// - MF-7 ON body (grant verified on): the background-work copy;
///   no button.
/// - MF-10 unknown state (grant not yet read, or the read threw):
///   a NEUTRAL checking line — not the off copy, not the on copy,
///   not the enablement button, no grant claim at all.
///
/// Juno condition C1 (Background Health Connect Sync package,
/// Dec 1, 2026): the card title and both body branches were
/// widened byte-exactly as ruled in JUNO-RULINGS.md §1b — the
/// background grant also syncs workouts and health data, not
/// just the Daily Score. The unknown branch
/// (`Checking background access…`) and the button label are
/// unchanged.

const _offBody =
    'Tabs can keep your Health Connect data up to date in the background, including workouts, and build your Daily Score, so your data and a score may be ready even on days you do not open the app. Android may delay background work to save battery, so updates are not guaranteed by a set time. To allow it, tap Open Health Connect Settings below, then tap Tabs, App permissions, Additional access, and turn on Background access.';
const _onBody =
    'Background access is on. Tabs can keep your Health Connect data up to date in the background, including workouts, and work on your Daily Score, a few times a day at most. Android may delay that work to save battery. When a background run creates a new Daily Score, Tabs can notify you if notifications are turned on for Tabs.';

/// The r51 fake HC service with a controllable background-grant
/// read (the base fake's real implementation would hit the
/// unmocked bridge channel and throw — the MF-10 failure shape).
class _BgHc extends r51.FakeHCService {
  _BgHc(super.status, {this.bg = false, this.bgThrows = false});

  bool bg;
  bool bgThrows;

  @override
  Future<bool> hasBackgroundAccess() async {
    if (bgThrows) {
      throw const HealthConnectException(
          'NO_CHANNEL', 'Health Connect bridge is not available.');
    }
    return bg;
  }
}

Future<void> _openCard(WidgetTester tester, _BgHc hc) async {
  final backend = r30g.LinkBackend()..pullBody = r29.pull();
  await r51.pumpSettings(tester, backend: backend, map: {}, hc: hc);
  await r51.openConnectedApps(tester);
  await tester.scrollUntilVisible(
    find.text('Background Health Sync'),
    200,
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Background Health Sync card (MF-7 / MF-10, Juno C1)', () {
    testWidgets('grant OFF: Juno-final off copy + settings button',
        (tester) async {
      await _openCard(
          tester, _BgHc(HealthConnectStatus.connected, bg: false));
      expect(find.text(_offBody), findsOneWidget);
      expect(find.text(_onBody), findsNothing);
      expect(find.text('Checking background access…'), findsNothing);
      expect(
          find.byKey(const ValueKey('open_hc_settings_background')),
          findsOneWidget);
      expect(find.text('Open Health Connect Settings'), findsOneWidget);
    });

    testWidgets('grant ON: Juno-final on copy, no button',
        (tester) async {
      await _openCard(
          tester, _BgHc(HealthConnectStatus.connected, bg: true));
      expect(find.text(_onBody), findsOneWidget);
      expect(find.text(_offBody), findsNothing);
      expect(find.text('Checking background access…'), findsNothing);
      expect(
          find.byKey(const ValueKey('open_hc_settings_background')),
          findsNothing);
    });

    testWidgets(
        'grant read FAILED: neutral checking state — no off copy, '
        'no on copy, no button, no grant claim', (tester) async {
      await _openCard(
          tester,
          _BgHc(HealthConnectStatus.connected, bgThrows: true));
      expect(find.text('Checking background access…'), findsOneWidget);
      expect(find.text(_offBody), findsNothing);
      expect(find.text(_onBody), findsNothing);
      expect(
          find.byKey(const ValueKey('open_hc_settings_background')),
          findsNothing);
    });
  });
}
