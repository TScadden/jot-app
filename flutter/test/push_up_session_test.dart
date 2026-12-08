// Push-Up View — session payload + saved-entry tests
// (ACCEPTANCE D3, Juno §§12–13 + usage conditions 5–7).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';

void main() {
  group('payload round-trip', () {
    test('camera session encodes and parses back exactly', () {
      const p = PushUpSessionPayload(
        reps: 24,
        sets: [10, 8, 6],
        seconds: 130,
        mode: PushUpSessionMode.camera,
      );
      final parsed = PushUpSessionPayload.tryParse(p.encode());
      expect(parsed, isNotNull);
      expect(parsed!.reps, 24);
      expect(parsed.sets, [10, 8, 6]);
      expect(parsed.seconds, 130);
      expect(parsed.mode, PushUpSessionMode.camera);
    });

    test('tap session records mode "tap"', () {
      const p = PushUpSessionPayload(
        reps: 5,
        sets: [5],
        seconds: 45,
        mode: PushUpSessionMode.tap,
      );
      final json = jsonDecode(p.encode()) as Map<String, dynamic>;
      expect(json['mode'], 'tap');
      expect(PushUpSessionPayload.tryParse(p.encode())!.mode,
          PushUpSessionMode.tap);
    });

    test('a corrected total may differ from the set sum (Juno §6)', () {
      // Steppers adjust the total only; the per-set record is
      // stored as counted. reps=26 over sets summing to 24 is a
      // valid, user-reviewed payload.
      const p = PushUpSessionPayload(
        reps: 26,
        sets: [10, 8, 6],
        seconds: 130,
        mode: PushUpSessionMode.camera,
      );
      final parsed = PushUpSessionPayload.tryParse(p.encode());
      expect(parsed, isNotNull);
      expect(parsed!.reps, 26);
      expect(parsed.sets, [10, 8, 6]);
    });

    test('strict parse rejects corrupted payloads', () {
      expect(PushUpSessionPayload.tryParse(''), isNull);
      expect(PushUpSessionPayload.tryParse('not json'), isNull);
      expect(
        PushUpSessionPayload.tryParse(
            '{"v":2,"reps":1,"sets":[1],"seconds":1,"mode":"camera"}'),
        isNull,
      );
      expect(
        PushUpSessionPayload.tryParse(
            '{"v":1,"reps":-1,"sets":[1],"seconds":1,"mode":"camera"}'),
        isNull,
      );
      expect(
        PushUpSessionPayload.tryParse(
            '{"v":1,"reps":1,"sets":[],"seconds":1,"mode":"camera"}'),
        isNull,
      );
      expect(
        PushUpSessionPayload.tryParse(
            '{"v":1,"reps":1,"sets":[1.5],"seconds":1,"mode":"camera"}'),
        isNull,
      );
      expect(
        PushUpSessionPayload.tryParse(
            '{"v":1,"reps":1,"sets":[1],"seconds":1,"mode":"nose"}'),
        isNull,
      );
    });
  });

  group('saved entry', () {
    test('carries the tag, the payload, and the ruled body', () {
      const p = PushUpSessionPayload(
        reps: 24,
        sets: [10, 8, 6],
        seconds: 130,
        mode: PushUpSessionMode.camera,
      );
      final entry = buildPushUpSessionEntry(
        id: 'entry-1',
        categoryId: 'cat-7',
        payload: p,
        timestampMs: 1765000000000,
      );
      expect(entry.id, 'entry-1');
      expect(entry.categoryId, 'cat-7');
      expect(entry.timestamp, 1765000000000);
      expect(entry.body, '24 push-ups · 3 sets · 2:10');
      expect(jsonDecode(entry.chips), ['Push-Up View']);
      expect(entry.manualText, p.encode());
      expect(isPushUpSessionEntry(entry), isTrue);
    });

    test('tap-mode body names tap mode (Juno §12)', () {
      const p = PushUpSessionPayload(
        reps: 1,
        sets: [1],
        seconds: 45,
        mode: PushUpSessionMode.tap,
      );
      final entry = buildPushUpSessionEntry(
        id: 'entry-2',
        categoryId: 'cat-7',
        payload: p,
        timestampMs: 1765000000000,
      );
      expect(entry.body, '1 push-up · 1 set · 0:45 · Tap mode');
    });

    test('an ordinary entry is not a Push-Up View entry', () {
      final entry = buildPushUpSessionEntry(
        id: 'entry-3',
        categoryId: 'cat-7',
        payload: const PushUpSessionPayload(
          reps: 3,
          sets: [3],
          seconds: 20,
          mode: PushUpSessionMode.camera,
        ),
        timestampMs: 1,
      );
      final other = entry.copyWith(manualText: '{}', chips: '[]');
      expect(isPushUpSessionEntry(other), isFalse);
    });
  });

  group('duration formatter (Juno §12)', () {
    test('m:ss under an hour, h:mm:ss at an hour and over', () {
      expect(PushUpViewStrings.formatDuration(45), '0:45');
      expect(PushUpViewStrings.formatDuration(130), '2:10');
      expect(PushUpViewStrings.formatDuration(95), '1:35');
      expect(PushUpViewStrings.formatDuration(3600), '1:00:00');
      expect(PushUpViewStrings.formatDuration(3725), '1:02:05');
    });
  });
}
