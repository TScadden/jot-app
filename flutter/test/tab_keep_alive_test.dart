import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/shell/tab_reentry.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

import 'test_helpers.dart';

/// Keep-alive tabs (Dec 22, 2026) — the fix for "the app is lagging
/// every time I switch tabs" (founder, Dec 22).
///
/// Before: leaving a dock tab disposed its screen and returning built
/// a new one, so every switch paid for constructing the whole
/// incoming screen inside the frame that handled the tap. On the
/// shell's own probe harness that frame cost 78-95ms on a return
/// visit, against 4-7ms for a frame of the 300ms slide.
///
/// After: each visited tab keeps a permanent slot, so a return is a
/// repaint. These tests pin the three things that has to be true for
/// the switch to stay correct, not merely fast:
///   1. a tab's screen State survives leaving and returning,
///   2. an off-stage tab is really off stage — not laid out, not
///      painted, not ticking,
///   3. the screen's own refresh still runs on return (what
///      destroy-and-rebuild used to give for free), and leaving a
///      tab still takes the keyboard down with it.
void main() {
  setUp(() {
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
  });

  Finder dockIcon(IconData icon) => find.descendant(
        of: find.byType(NavDockSolid),
        matching: find.byIcon(icon),
      );

  /// Home animates forever, so never pumpAndSettle here.
  Future<void> select(WidgetTester tester, IconData icon) async {
    await tester.tap(dockIcon(icon));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
  }

  Finder slot(String tab) =>
      find.byKey(ValueKey('tab_slot_$tab'), skipOffstage: false);

  bool isOffstage(WidgetTester tester, String tab) =>
      tester.widget<Offstage>(slot(tab)).offstage;

  testWidgets('a tab screen keeps its State across leaving and returning',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await select(tester, Icons.assignment);
    final toolsState = tester.state(find.byType(ToolsScreen));

    await select(tester, Icons.home);
    await select(tester, Icons.assignment);

    // The SAME State object, so nothing the screen holds — scroll
    // position, query, loaded glances — had to be rebuilt.
    expect(tester.state(find.byType(ToolsScreen)), same(toolsState));
  });

  testWidgets('tabs mount lazily and an off-stage tab stays off stage',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await tester.pump(const Duration(milliseconds: 550));

    // Cold start builds Home alone: an unvisited tab has no slot, so
    // a launch never pays for screens the user has not opened.
    expect(slot('home'), findsOneWidget);
    expect(slot('tools'), findsNothing);
    expect(slot('quickLog'), findsNothing);
    expect(slot('heart'), findsNothing);
    expect(isOffstage(tester, 'home'), isFalse);

    await select(tester, Icons.assignment);
    expect(slot('tools'), findsOneWidget);
    expect(isOffstage(tester, 'tools'), isFalse);
    // Home is parked, not disposed: still in the tree, off stage.
    expect(slot('home'), findsOneWidget);
    expect(isOffstage(tester, 'home'), isTrue);
    // Off stage means off the hit path and out of the finders too.
    expect(find.byKey(const ValueKey('home_screen')), findsNothing);

    // A parked tab's tickers are off, so its animations neither run
    // nor schedule frames while the user is elsewhere.
    final ticker = tester.widget<TickerMode>(
      find
          .descendant(
            of: slot('home'),
            matching: find.byType(TickerMode, skipOffstage: false),
            skipOffstage: false,
          )
          .first,
    );
    expect(ticker.enabled, isFalse);
  });

  testWidgets('returning to a tab refreshes it and leaves the keyboard down',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await select(tester, Icons.assignment);

    // Focus Tools' search field, then leave the tab. Disposal used to
    // drop the focus for free; the shell now does it explicitly, so a
    // live field cannot hold the keyboard up over the next tab.
    await tester.tap(find.byKey(const ValueKey('tools_search')));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    await select(tester, Icons.home);
    expect(tester.testTextInput.isVisible, isFalse);

    await select(tester, Icons.assignment);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.byType(ToolsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reentry signal re-runs a screen load', (tester) async {
    // The screen half of the contract: a kept-alive screen no longer
    // re-runs its open-time loads by being rebuilt, so it must do it
    // when the signal fires. Counted on Tools' membership read, one
    // of the loads its initState fires.
    var reads = 0;
    final reentry = TabReentrySignal();
    addTearDown(reentry.dispose);

    await tester.pumpWidget(MaterialApp(
      home: ToolsScreen(
        reentry: reentry,
        membershipReader: () async {
          reads++;
          return <String, dynamic>{'unlimited': false};
        },
      ),
    ));
    await tester.pump(const Duration(milliseconds: 550));
    expect(reads, 1, reason: 'the mount load');

    reentry.notifyReentered();
    await tester.pump(const Duration(milliseconds: 550));
    expect(reads, 2, reason: 'the reentry refresh');

    // The signal is dropped with the screen, so a fire after
    // disposal cannot touch a dead State.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    reentry.notifyReentered();
    await tester.pump();
    expect(reads, 2);
    expect(tester.takeException(), isNull);
  });
}
