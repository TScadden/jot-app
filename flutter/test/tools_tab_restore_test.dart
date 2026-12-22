import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';

import 'test_helpers.dart';

const _tools = ValueKey('tools_screen');
const _search = ValueKey('tools_search');
const _scroll = ValueKey('tools_scroll');

Finder _dockIcon(IconData icon) => find.descendant(
      of: find.byType(NavDockSolid),
      matching: find.byIcon(icon),
    );

Future<void> _select(WidgetTester tester, IconData icon) async {
  await tester.tap(_dockIcon(icon));
  await tester.pump();
  // Home has repeating animations, so don't wait for all tickers to settle.
  await tester.pump(const Duration(milliseconds: 550));
}

double _offset(WidgetTester tester) =>
    tester.widget<ListView>(find.byKey(_scroll)).controller!.offset;

void main() {
  setUp(() {
    mockHealthConnectUnavailable();
    mockHcPersistedGrantUnset();
  });

  testWidgets('Tools restores the query after leaving the dock tab',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await _select(tester, Icons.assignment);
    await tester.enterText(find.byKey(_search), 'xyz-no-tools');
    await tester.pump();
    expect(find.text('No tools match "xyz-no-tools".'), findsOneWidget);

    await _select(tester, Icons.home);
    expect(find.byKey(_tools), findsNothing);
    await _select(tester, Icons.assignment);
    expect(find.text('xyz-no-tools'), findsOneWidget);
    expect(find.text('No tools match "xyz-no-tools".'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('Tools restores the browse scroll offset after a tab remount',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MainShell()));
    await _select(tester, Icons.assignment);
    await tester.drag(find.byKey(_scroll), const Offset(0, -260));
    await tester.pump(const Duration(milliseconds: 550));
    final before = _offset(tester);
    expect(before, greaterThan(100));

    await _select(tester, Icons.home);
    expect(find.byKey(_tools), findsNothing);
    await _select(tester, Icons.assignment);
    expect(_offset(tester), closeTo(before, 1));
  });

  testWidgets('Changing the shell account discards the Tools browse query',
      (tester) async {
    final owner = ValueNotifier<String>('first@example.test');
    addTearDown(owner.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ValueListenableBuilder(
        valueListenable: owner,
        builder: (context, email, child) => MainShell(email: email),
      ),
    ));
    await _select(tester, Icons.assignment);
    await tester.enterText(find.byKey(_search), 'old-account-text');
    await tester.pump();
    expect(find.text('old-account-text'), findsOneWidget);

    owner.value = 'second@example.test';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.byKey(_search), findsOneWidget);
    expect(find.text('old-account-text'), findsNothing);
    expect(_offset(tester), 0);
  });
}
