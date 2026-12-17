// =====================================================================
// B1 — app-open haptics fail-first tests (Packet C, TabsFactory)
// =====================================================================
// Landed Dec 17, 2026 on crew/haptics-app-open (base: integration
// head b36bd3c6), from the filed B1 brief of record
// (~/workspace/codex-bridge/job-haptics-b1-failfirst.json) and the
// staged draft in ~/workspace/build-haptics-app-open/. The Dec 16
// Codex B1 job completed hollow (no branch, no commits); this file
// is the coordinator's re-issue under the TabsFactory process.
//
// THE CHANGE THESE TESTS PIN (B2 implements it):
// Today the splash plays a heartbeat sound via
// SplashScreen._playRealHeartbeat() (audioplayers), gated by the
// Settings -> Customize 'Opening sound' toggle
// (settings_opening_sound_enabled, default ON). Target: the sound
// is replaced by exactly ONE haptic pulse (HapticFeedback.vibrate)
// fired at the spike moment of the splash animation, governed by
// the same toggle (OFF = no pulse, no sound). The founder's timing
// note is the point: the shipped sound sits slightly off the spike;
// the pulse must land ON the spike.
//
// THE SPIKE MOMENT (the binding for case b):
// The trace path (_OpeningTracePainter._points, stage coords) is
//   (186,480) (385,480) (395,466) (404,492) (416,404) (428,512)
//   (437,490) (556,490)
// Segment lengths: 199, 17.204, 27.513, 88.814, 108.664, 23.770,
// 119 — total 583.965 stage px. The QRS spike PEAK is the point
// (416,404); cumulative length to the peak is 332.531, a path
// fraction of 0.56942. openingTraceProgressAt reaches 0.56942 at
// seg = 0.52424 of the 1100–2300ms draw, i.e. at ~1729ms. The test
// derives the millisecond from openingTraceProgressAt itself
// (first ms whose progress >= the peak fraction) instead of
// hard-coding it, and never references openingHeartbeatAtMs
// (1550) — the sound call's position is exactly what the founder
// said sits off the spike.
// =====================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

Widget _wrap(Widget child) {
  return MaterialApp(home: child);
}

/// Path-length fraction of the QRS spike peak (416,404) along the
/// trace, computed from the painter's stage geometry (see header).
const double _spikePeakFraction = 332.531 / 583.965;

/// First animation millisecond at which the trace draw reaches the
/// spike peak. Derived from the production timeline function so
/// the test tracks the choreography, not a copied constant.
int _spikeMs() {
  for (var ms = 0; ms <= openingDurationMs; ms++) {
    if (openingTraceProgressAt(ms) >= _spikePeakFraction) return ms;
  }
  throw StateError('trace never reaches the spike peak');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('B1 app-open haptics (fail-first)', () {
    // (a) NO AUDIO -------------------------------------------------
    // Intended RED on base: driving the real splash path (no
    // injected player) with the setting ON invokes the audioplayers
    // global 'init' probe and the player's calls; the recording
    // below is therefore non-empty and the expect fails.
    testWidgets('(a) the splash path invokes no audio playback',
        (tester) async {
      final audioCalls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers.global'),
        (call) async {
          audioCalls.add('global:${call.method}');
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers'),
        (call) async {
          audioCalls.add('player:${call.method}');
          return 1;
        },
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(
            const MethodChannel('xyz.luan/audioplayers.global'), null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('xyz.luan/audioplayers'), null);
      });

      await tester.pumpWidget(_wrap(SplashScreen(
        openingSoundEnabled: () async => true,
      )));
      // Run the whole opening, well past the 1550ms sound slot.
      await tester.pump(const Duration(milliseconds: 3900));
      expect(audioCalls, isEmpty, reason: 'splash invoked audio: $audioCalls');
    });

    // (b) ONE HAPTIC ON THE SPIKE --------------------------------
    // Intended RED on base: zero HapticFeedback.vibrate calls are
    // observed on SystemChannels.platform, so the count expect
    // fails. (A pulse observed at 1550ms instead of the spike
    // would fail the timing arms the same way.)
    testWidgets('(b) exactly one haptic pulse, fired at the spike '
        'moment', (tester) async {
      final platformCalls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        platformCalls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(
          SystemChannels.platform, null));

      int haptics() => platformCalls
          .where((c) => c.method == 'HapticFeedback.vibrate')
          .length;

      final spike = _spikeMs();
      await tester.pumpWidget(_wrap(SplashScreen(
        openingSoundEnabled: () async => true,
      )));
      // Just before the spike peak is drawn: no pulse yet.
      await tester.pump(Duration(milliseconds: spike - 1));
      expect(haptics(), 0);
      // Crossing the spike moment: exactly one pulse.
      await tester.pump(const Duration(milliseconds: 2));
      expect(haptics(), 1);
      // The rest of the opening: still exactly one.
      await tester.pump(const Duration(milliseconds: 3900));
      expect(haptics(), 1);
    });

    // (c) TOGGLE GOVERNS -------------------------------------------
    // Two arms in one case. The ON arm is case (b)'s expect and is
    // RED on base (zero pulses) — the failure the S1 brief names
    // for this item: on base the toggle gates sound only, so the
    // ON arm produces audio, never a pulse. The OFF arm is the
    // suppression expect: with the setting OFF, no pulse fires
    // however long the opening runs. Post-B2 the whole case is
    // green only if BOTH arms hold. Each arm gets its own key so
    // the second pumpWidget builds a genuinely fresh splash (an
    // unkeyed same-type replacement would reuse the first arm's
    // State and never re-read the setting).
    testWidgets('(c) the Opening sound toggle governs the haptic: '
        'ON pulses once, OFF never', (tester) async {
      final platformCalls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        platformCalls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(
          SystemChannels.platform, null));

      int haptics() => platformCalls
          .where((c) => c.method == 'HapticFeedback.vibrate')
          .length;

      // ON arm.
      await tester.pumpWidget(_wrap(SplashScreen(
        key: const ValueKey('haptics-on-arm'),
        openingSoundEnabled: () async => true,
      )));
      await tester.pump(const Duration(milliseconds: 3900));
      expect(haptics(), 1, reason: 'ON arm: expected the spike pulse');

      // OFF arm (fresh splash, new key -> new State).
      platformCalls.clear();
      await tester.pumpWidget(_wrap(SplashScreen(
        key: const ValueKey('haptics-off-arm'),
        openingSoundEnabled: () async => false,
      )));
      await tester.pump(const Duration(milliseconds: 3900));
      expect(haptics(), 0, reason: 'OFF arm: toggle must suppress');
    });
  });
}
