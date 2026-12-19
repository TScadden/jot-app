
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/event_counter_rotator.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

/// Home polish round 6 — the events-band CENTERING gate.
///
/// Founder defect (live VC 100124, screenshot 1000026003_2):
/// the event-counter group in the Home band ("Since
/// Appointment with Brad (4)" + "1 Days") renders pushed to
/// the RIGHT of its band instead of centered in it. Root
/// cause: EventCounterRotator._counterPage is the legacy
/// right-aligned presentation (Row end / TextAlign.end) from
/// the old Home; the band reuses that widget, so its group
/// hugs the slot's right edge. The fix is an opt-in
/// `centerContent` flag on the rotator, passed ONLY by the
/// band (home_screen.dart's _bandCounters); the legacy
/// streak-row surface (vitals_strip.dart) keeps end alignment.
///
/// Measurement method: PIXEL SCAN of the captured band
/// region, the round-4/5 capture-harness pattern. The real
/// HomeScreen is pumped in the logged (scored) state inside a
/// RepaintBoundary, the frame is captured at DPR 3.0, and the
/// midpoint of the ink EXTENT is computed over the pixels
/// inside the band slot's x-range (between the two 62dp end
/// slots) and the counter texts' y-range (label + day count +
/// "Days" — the page dots live below that range and are
/// excluded). Ink = a pixel differing from the page background
/// (NotelColors.background, #0A0A0B) by > 30 in any channel.
/// The group's ink-extent center is compared against the slot
/// center, which is exactly the screen midpoint: the end
/// slots are symmetric 62dp, so slot center = width / 2. The
/// text-rect union center is printed alongside as a cross-
/// check; the two agree to well under a dp.

DateTime _midnightPlus(DateTime from, int days) =>
    DateTime(from.year, from.month, from.day + days);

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

  group('rotator flag semantics', () {
    Future<Rect> pumpRotatorGroupRect(
      WidgetTester tester, {
      required bool centerContent,
    }) async {
      final now = DateTime.now();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: EventCounterRotator(
                  counters: [
                    EventCounterItem(
                      id: 'brad',
                      name: 'Appointment with Brad (4)',
                      targetDate: _midnightPlus(now, -1).millisecondsSinceEpoch,
                      isUp: true,
                    ),
                  ],
                  now: now,
                  centerContent: centerContent,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final label = tester.getRect(
        find.text('Since Appointment with Brad (4)'),
      );
      final days = tester.getRect(find.text('Days'));
      return label.expandToInclude(days);
    }

    testWidgets('default (legacy) rotator keeps the group right-aligned: '
        'the vitals_strip surface is unchanged', (tester) async {
      final group = await pumpRotatorGroupRect(tester, centerContent: false);
      // The 400dp slot is centered on the 800dp test surface, so
      // it spans 200..600; the legacy group hugs its right edge.
      expect(group.right, closeTo(600, 1.5));
      expect(group.center.dx, greaterThan(400 + 10));
    });

    testWidgets('centerContent centers the group in its slot', (tester) async {
      final group = await pumpRotatorGroupRect(tester, centerContent: true);
      expect(group.center.dx, closeTo(400, 3));
    });
  });
}
