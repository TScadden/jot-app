import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

ToolOrderStore _order() => ToolOrderStore()
  ..debugSetIO(read: (_) async => null, write: (_, _) async {});

Widget _screen(Map<String, ToolsLiveRead> sources, {Key? key}) => MaterialApp(
      home: ToolsScreen(key: key, orderStore: _order(), liveReads: sources),
    );

void _signInFixture(String email) {
  FlutterSecureStorage.setMockInitialValues({
    'auth_token': 'token-$email',
    'user_email': email,
  });
}

void main() {
  setUp(() {
    _signInFixture('first@example.com');
    PatternsCacheSession.debugInProcessLocks = true;
    LabsGate.debugIdentityReader = () async => null;
    LabsGate.debugResolveOverride = () async => LabsGateResolution.off;
  });

  tearDown(() {
    PatternsCacheSession.debugInProcessLocks = false;
    PatternsCacheSession.debugResetInProcessLocks();
    LabsGate.debugIdentityReader = null;
    LabsGate.debugResolveOverride = null;
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('Tools paints ready Habits and Water while profile and Labs wait',
      (tester) async {
    final profile = Completer<ToolLive?>();
    final labs = Completer<ToolLive?>();
    final gate = Completer<LabsGateResolution>();
    LabsGate.debugResolveOverride = () => gate.future;
    var habitsReads = 0;
    var waterReads = 0;
    var labsReads = 0;
    await tester.pumpWidget(_screen({
      'habits': () async {
        habitsReads++;
        return const ToolLive(value: '2', caption: 'ready habits');
      },
      'water': () async {
        waterReads++;
        return const ToolLive(value: '32', caption: 'ready water');
      },
      'blood_pressure': () => profile.future,
      'labs': () {
        labsReads++;
        return labs.future;
      },
    }));
    await tester.pumpAndSettle();
    expect(find.text('ready habits'), findsOneWidget);
    expect(find.text('ready water'), findsOneWidget);
    expect(find.text('fresh pressure'), findsNothing);
    expect(labsReads, 0);

    gate.complete(LabsGateResolution.on);
    await tester.pumpAndSettle();
    expect(labsReads, 1);
    expect(habitsReads, 1);
    expect(waterReads, 1);
    expect(find.text('ready habits'), findsOneWidget);
    expect(find.text('ready water'), findsOneWidget);
    expect(profile.isCompleted, isFalse);
    expect(labs.isCompleted, isFalse);

    await tester.enterText(find.byKey(const ValueKey('tools_search')), 'notes');
    await tester.pumpAndSettle();
    expect(find.text('Notes'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('tools_search')), '');
    await tester.pumpAndSettle();
    profile.complete(const ToolLive(value: '118/76', caption: 'fresh pressure'));
    await tester.pumpAndSettle();
    expect(find.text('fresh pressure'), findsOneWidget);
    expect(labs.isCompleted, isFalse);
    labs.complete(null);
    await tester.pumpAndSettle();
  });

  testWidgets('a completion from a disposed Tools route is discarded',
      (tester) async {
    final oldWater = Completer<ToolLive?>();
    var oldReads = 0;
    await tester.pumpWidget(_screen({
      'water': () {
        oldReads++;
        return oldWater.future;
      },
    }, key: const ValueKey('old')));
    await tester.pumpAndSettle();
    expect(oldReads, 1);
    await tester.pumpWidget(_screen({
      'water': () async =>
          const ToolLive(value: '12', caption: 'new route water'),
    }, key: const ValueKey('next')));
    await tester.pumpAndSettle();
    oldWater.complete(const ToolLive(value: '98', caption: 'obsolete water'));
    await tester.pumpAndSettle();
    expect(find.text('new route water'), findsOneWidget);
    expect(find.text('obsolete water'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an in-flight previous-account result is not painted',
      (tester) async {
    final oldWater = Completer<ToolLive?>();
    var oldReads = 0;
    await tester.pumpWidget(_screen({
      'water': () {
        oldReads++;
        return oldWater.future;
      },
    }));
    await tester.pumpAndSettle();
    expect(oldReads, 1);
    _signInFixture('new@example.com');
    oldWater.complete(const ToolLive(value: '98', caption: 'old account water'));
    await tester.pumpAndSettle();
    expect(find.text('old account water'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
