import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/theme/micro_interactions.dart';

/// Tap micro-interactions (Dec 2026): the payoff frame each of these
/// adds must not change what the control finally shows, and must
/// collapse to the final state under reduced motion.

Widget _app(Widget child, {bool reduceMotion = false}) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: MaterialApp(home: Scaffold(body: Center(child: child))),
    );

void main() {
  group('PopCheck', () {
    testWidgets('shows no tick unchecked, settles on a tick when checked',
        (tester) async {
      await tester.pumpWidget(
          _app(const PopCheck(checked: false, color: Colors.black)));
      expect(find.byIcon(Icons.check_rounded), findsNothing);

      await tester.pumpWidget(
          _app(const PopCheck(checked: true, color: Colors.black)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      // Mid-flight the tick overshoots past its final size.
      await tester.pump(const Duration(milliseconds: 180));
      final mid = tester
          .widget<Transform>(find.ancestor(
              of: find.byIcon(Icons.check_rounded),
              matching: find.byType(Transform)))
          .transform
          .getMaxScaleOnAxis();
      expect(mid, greaterThan(1.0));
      await tester.pumpAndSettle();
      final end = tester
          .widget<Transform>(find.ancestor(
              of: find.byIcon(Icons.check_rounded),
              matching: find.byType(Transform)))
          .transform
          .getMaxScaleOnAxis();
      expect(end, closeTo(1.0, 0.001));
    });

    testWidgets('reduced motion renders the tick with no animation',
        (tester) async {
      await tester.pumpWidget(_app(
          const PopCheck(checked: true, color: Colors.black),
          reduceMotion: true));
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(
          find.ancestor(
              of: find.byIcon(Icons.check_rounded),
              matching: find.byType(Transform)),
          findsNothing);
    });
  });

  group('ConfirmInPlaceIconButton', () {
    testWidgets('swaps to a tick after the action, then back',
        (tester) async {
      var ran = 0;
      await tester.pumpWidget(_app(ConfirmInPlaceIconButton(
        icon: Icons.ios_share,
        color: Colors.black,
        holdFor: const Duration(milliseconds: 300),
        onPressed: () async => ran++,
      )));
      await tester.tap(find.byIcon(Icons.ios_share));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(ran, 1);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.ios_share), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });

    testWidgets('a failed action shows no tick', (tester) async {
      await tester.pumpWidget(_app(ConfirmInPlaceIconButton(
        icon: Icons.ios_share,
        color: Colors.black,
        onPressed: () async => throw StateError('no'),
      )));
      await tester.tap(find.byIcon(Icons.ios_share));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.byIcon(Icons.ios_share), findsOneWidget);
    });
  });

  group('ProgressInPlaceButton', () {
    testWidgets('label → spinner → done label → label', (tester) async {
      final gate = Completer<void>();
      await tester.pumpWidget(_app(ProgressInPlaceButton(
        label: 'Export PDF',
        doneLabel: 'Exported',
        color: Colors.black,
        holdFor: const Duration(milliseconds: 300),
        onPressed: () => gate.future,
      )));
      expect(find.text('Export PDF'), findsOneWidget);

      await tester.tap(find.text('Export PDF'));
      await tester.pump();
      expect(find.byKey(const Key('progressInPlaceSpinner')), findsOneWidget);

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Exported'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Export PDF'), findsOneWidget);
    });

    testWidgets('null onPressed leaves the button disabled', (tester) async {
      await tester.pumpWidget(_app(const ProgressInPlaceButton(
        label: 'Export PDF',
        color: Colors.black,
        onPressed: null,
      )));
      expect(
          tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
          isNull);
    });
  });

  group('AttentionBell', () {
    testWidgets('dot lands after the swing, not with it', (tester) async {
      await tester.pumpWidget(_app(AttentionBell(
          hasUnread: false, onPressed: () {}, color: Colors.black)));
      await tester.pumpWidget(_app(AttentionBell(
          hasUnread: true, onPressed: () {}, color: Colors.black)));

      // Early in the swing the bell is rotated and the dot is not out.
      await tester.pump(const Duration(milliseconds: 160));
      final angleEarly = tester
          .widget<Transform>(find.ancestor(
              of: find.byIcon(Icons.notifications),
              matching: find.byType(Transform)))
          .transform
          .getRotation();
      expect(angleEarly.isIdentity(), isFalse);
      expect(find.byType(DecoratedBox), findsNothing);

      await tester.pumpAndSettle();
      expect(find.byType(DecoratedBox), findsOneWidget);
    });

    testWidgets('reduced motion shows the dot at once', (tester) async {
      await tester.pumpWidget(
          _app(
              AttentionBell(
                  hasUnread: true, onPressed: () {}, color: Colors.black),
              reduceMotion: true));
      expect(find.byType(DecoratedBox), findsOneWidget);
    });
  });
}
