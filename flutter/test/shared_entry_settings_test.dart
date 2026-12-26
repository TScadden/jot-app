import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';

import 'settings_r29_test.dart' as r29;
import 'settings_r30_google_test.dart' as r30g;
import 'settings_r51_connstate_test.dart' as r51;

/// Shared Home (Dec 6, 2026) — the Connected Apps "Shared"
/// entry (ACCEPTANCE S5).
///
/// Founder direction: "Shared" is its OWN entry — its own
/// section + card, visually separate from the AI Apps block, not
/// nested inside the Connect an AI area. This test drives the
/// real Settings screen through the Round 51 harness and proves:
/// the entry exists with Juno's subline, it sits BELOW the
/// Connect an AI button and ABOVE Advanced Data Sources (its
/// own section, not part of either neighbor), and tapping it
/// opens the Shared screen.
void main() {
  testWidgets('Connected Apps: Shared entry is its own section '
      'and opens the Shared screen', (tester) async {
    final backend = r30g.LinkBackend()..pullBody = r29.pull();
    await r51.pumpSettings(
      tester,
      backend: backend,
      map: {},
      hc: r51.FakeHCService(HealthConnectStatus.connected),
    );
    await r51.openConnectedApps(tester);

    final entry = find.byKey(const ValueKey('shared_entry'));
    expect(entry, findsOneWidget);
    expect(
      find.text("See who you're sharing with and what they can see."),
      findsOneWidget,
    );

    // Positional proof of separateness (tile grid, Dec 26, 2026):
    // the Shared tile sits in ACCOUNTS, below the AI tile and above
    // the Advanced Data Sources section — it is never nested in the
    // Connect an AI area.
    final entryRect = tester.getRect(entry);
    final aiRect = tester.getRect(find.byKey(const ValueKey('connected_tile_ai')));
    final advancedRect = tester.getRect(find.text('ADVANCED DATA SOURCES'));
    expect(entryRect.top, greaterThan(aiRect.bottom));
    expect(entryRect.bottom, lessThan(advancedRect.top));

    // Tapping opens the Shared screen: its app-bar title and
    // Juno explainer render (the explainer is static screen
    // chrome, present whatever the share fetch returns). NOTE:
    // no pumpAndSettle here — the harness backend's session
    // store never answers under FakeAsync, so the screen's
    // shares load (and its loading indicator) never completes
    // in this harness; bounded pumps carry the route transition
    // and the assertions target the static chrome, which is
    // what this entry test owns.
    await tester.tap(entry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Shared'), findsWidgets);
    expect(
      find.text("Everyone you're sharing your Tabs data with, and "
          'exactly what each of them can see. Changes take effect '
          'right away.'),
      findsOneWidget,
    );
  });
}
