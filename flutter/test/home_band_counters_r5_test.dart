
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/event_counter_rotator.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

/// Home polish round 5, workstream (f) + addendum — the
/// event-counters BAND in the check-in strip's slot.
///
/// Founder (Nov 10, 2026): the events show up where the 1–5
/// score is; while the score is there the events are hidden;
/// the moment the user logs the score, the events fade back
/// into view. Multiple events swipe between them and
/// auto-advance every ~3 seconds (addendum); archived or
/// deleted counters never show, and the band tracks counter
/// state live. Presentation is the old Home's own
/// EventCounterRotator, unchanged.

DateTime _midnightPlus(DateTime from, int days) =>
    DateTime(from.year, from.month, from.day + days);

EventCounterItem _item(
        String id, String name, DateTime target, bool isUp) =>
    EventCounterItem(
      id: id,
      name: name,
      targetDate: target.millisecondsSinceEpoch,
      isUp: isUp,
      autoUp: false,
      isFavorite: false,
      isArchived: false,
    );

void main() {
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    HomeDataCache.instance.debugSetStore(
      read: (k) async => null,
      write: (k, v) async {},
      delete: (k) async {},
    );
    HomeDataCache.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => call.method == 'readAll' ? <String, String>{} : null,
    );
  });
  tearDown(() {
    HomeDataCache.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
  });

  group('rotator addendum units', () {
    Future<void> pumpRotator(
      WidgetTester tester,
      List<({String id, String name, DateTime target, bool isUp})> specs,
    ) async {
      final now = DateTime.now();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: EventCounterRotator(
                counters: [
                  for (final s in specs)
                    // The rotator consumes EventCounterItem via
                    // settings_profile; build through its fromMap
                    // twin by way of the public constructor below.
                    _item(s.id, s.name, s.target, s.isUp),
                ],
                now: now,
                advanceInterval: const Duration(seconds: 3),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets(
        'auto-advance suspends while the app is backgrounded and '
        'resumes in the foreground', (tester) async {
      final now = DateTime.now();
      await pumpRotator(tester, [
        (id: 'a', name: 'Alpha', target: _midnightPlus(now, 7), isUp: false),
        (id: 'b', name: 'Beta', target: _midnightPlus(now, -3), isUp: true),
      ]);
      expect(find.text('Until Alpha'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Until Alpha'), findsOneWidget);

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Since Beta'), findsOneWidget);
    });

    testWidgets(
        'when the shown counter leaves the set, the band settles '
        'on the remaining counter (no blank page)', (tester) async {
      final now = DateTime.now();
      await pumpRotator(tester, [
        (id: 'a', name: 'Alpha', target: _midnightPlus(now, 7), isUp: false),
        (id: 'b', name: 'Beta', target: _midnightPlus(now, -3), isUp: true),
      ]);
      expect(find.text('Until Alpha'), findsOneWidget);
      await pumpRotator(tester, [
        (id: 'b', name: 'Beta', target: _midnightPlus(now, -3), isUp: true),
      ]);
      expect(find.text('Since Beta'), findsOneWidget);
      expect(find.byType(PageView), findsNothing);
      await tester.pump(const Duration(seconds: 8));
      expect(find.text('Since Beta'), findsOneWidget);
    });
  });
}
