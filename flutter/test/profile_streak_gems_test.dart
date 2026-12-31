import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';

import 'profile_tiles_test.dart' as tiles;
import 'settings_r29_test.dart' as r29;

/// Streak + Gems on Profile (Tyson picked option C, Dec 31 2026):
/// two cards above the tile row, each a doorway to its screen.
/// The numbers are DISPLAY ONLY — the streak off the settled
/// StreakState, the balance off the server value GemService holds.
Future<void> pumpProfile(
  WidgetTester tester, {
  required Map<String, String> streakDisk,
  VoidCallback? onOpenStreak,
  VoidCallback? onOpenGems,
}) async {
  StreakStore.instance.debugReset();
  StreakStore.instance.debugSetStore(
    read: (k) async => streakDisk[k],
    write: (k, v) async => streakDisk[k] = v,
    delete: (k) async => streakDisk.remove(k),
  );
  addTearDown(StreakStore.instance.debugReset);
  tester.view.physicalSize = const Size(1080, 3400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final backend = r29.FakeSettingsBackend()..pullBody = r29.pull();
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileScreen(
        backend: backend,
        settingsStore: r29.fakeStore(<String, String>{
          SettingsStore.userContextHiddenKey: 'false',
        }),
        onOpenStreak: onOpenStreak,
        onOpenGems: onOpenGems,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('both cards render, and the streak card reads the settled '
      'state', (tester) async {
    await pumpProfile(
      tester,
      streakDisk: {
        StreakStore.storageKey: tiles.streakBlob(days: 61, best: 68),
      },
    );
    expect(find.byKey(const ValueKey('profile_streak_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('profile_gems_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('profile_streak_week')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('profile_streak_card')),
        matching: find.text('61'),
      ),
      findsOneWidget,
    );
    expect(find.text('Best 68 days'), findsOneWidget);
  });

  testWidgets('Day streak is never shown twice — the tile row counts days '
      'logged instead', (tester) async {
    await pumpProfile(
      tester,
      streakDisk: {
        StreakStore.storageKey: tiles.streakBlob(days: 61, best: 68),
      },
    );
    expect(find.text('Day streak'), findsOneWidget);
    expect(find.text('Days logged'), findsOneWidget);
  });

  testWidgets('the cards open Streak and the Gem Store', (tester) async {
    var streak = 0;
    var gems = 0;
    await pumpProfile(
      tester,
      streakDisk: {
        StreakStore.storageKey: tiles.streakBlob(days: 3, best: 3),
      },
      onOpenStreak: () => streak++,
      onOpenGems: () => gems++,
    );
    await tester.tap(find.byKey(const ValueKey('profile_streak_card')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('profile_gems_card')));
    await tester.pump();
    expect(streak, 1);
    expect(gems, 1);
  });

  testWidgets('an unknown balance shows a placeholder, never a zero',
      (tester) async {
    GemService.instance.debugReset();
    addTearDown(GemService.instance.debugReset);
    await pumpProfile(
      tester,
      streakDisk: {
        StreakStore.storageKey: tiles.streakBlob(days: 3, best: 3),
      },
    );
    final balance = tester.widget<Text>(
      find.byKey(const ValueKey('profile_gems_balance')),
    );
    expect(balance.data, GemService.instance.balance?.toString() ?? '—');
  });

  testWidgets('no streak record leaves the cards at zero and the week empty',
      (tester) async {
    await pumpProfile(tester, streakDisk: {});
    expect(find.byKey(const ValueKey('profile_streak_week')), findsNothing);
    expect(find.text('Best 0 days'), findsOneWidget);
  });
}
