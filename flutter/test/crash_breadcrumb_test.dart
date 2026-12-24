import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/crash_breadcrumb_store.dart';

/// Crash breadcrumb (Dec 24, 2026).
///
/// Tabs reports crashes to Sentry and Crashlytics, and a Claude session
/// can read neither, so every "the app keeps crashing" has started with
/// asking the person what they were doing. These pin the two things the
/// breadcrumb must get right:
///
/// - a Dart crash leaves its TYPE and our own frames, and never its
///   message (an exception message can carry health values);
/// - a run the system KILLS leaves no Dart error at all, and is visible
///   only as a run that started and never recorded a clean exit.
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('crash-breadcrumb-');
    CrashBreadcrumbStore.debugDirectoryOverride = dir;
    CrashBreadcrumbStore.instance.debugReset();
  });

  tearDown(() {
    CrashBreadcrumbStore.debugDirectoryOverride = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  final store = CrashBreadcrumbStore.instance;

  group('what the last run left', () {
    test('a clean exit leaves the next launch nothing to report', () async {
      await store.markRunning(build: '100326+100326');
      await store.markCleanExit();

      store.debugReset();
      await store.markRunning(build: '100326+100326');
      expect(store.uncleanExitAtMs, isNull);
      expect(store.lastFatal, isNull);
    });

    test('a run that never says goodbye is reported as an unclean exit, '
        'which is the only trace a killed process leaves', () async {
      final killedAt = DateTime(2026, 12, 24, 4, 39);
      await store.markRunning(build: '100325+100325', now: killedAt);
      // No markCleanExit: the process was killed where it stood.

      store.debugReset();
      await store.markRunning(build: '100325+100325');
      expect(store.uncleanExitAtMs, killedAt.millisecondsSinceEpoch);
      expect(store.lastFatal, isNull,
          reason: 'a kill throws nothing, so there is no Dart error to pair '
              'with it — that pairing is what identifies it');
    });

    test('a fatal Dart error is carried to the next launch, with its type '
        'and our frames but never its message', () async {
      await store.markRunning(build: '100325+100325');
      await store.recordFatal(
        StateError('resting hr 181 bpm is out of range'),
        StackTrace.fromString(
          '#0      FoodScreen._verdict (package:tabs_lab/src/features/tools/'
          'food_screen.dart:204:12)\n'
          '#1      _rootRun (dart:async/zone.dart:1399:13)\n'
          '#2      SomePlugin.call (package:other_plugin/plugin.dart:88:3)\n',
        ),
        build: '100325+100325',
        now: DateTime(2026, 12, 24, 4, 39),
      );

      store.debugReset();
      await store.markRunning(build: '100326+100326');
      final fatal = store.lastFatal;
      expect(fatal, isNotNull);
      expect(fatal!['type'], 'StateError');
      expect(fatal['build'], '100325+100325');
      expect(fatal['frames'], ['src/features/tools/food_screen.dart:204']);

      final serialized = fatal.toString();
      expect(serialized, isNot(contains('181')),
          reason: 'the message can carry health values and is never stored');
      expect(serialized, isNot(contains('resting hr')));
      expect(serialized, isNot(contains('other_plugin')),
          reason: 'only our own frames are trusted');
    });

    test('a crash and then a kill both show, so one does not hide the other',
        () async {
      await store.markRunning(build: '100325+100325');
      await store.recordFatal(ArgumentError('x'), StackTrace.current);
      store.debugReset();

      final killedAt = DateTime(2026, 12, 24, 5);
      await store.markRunning(build: '100325+100325', now: killedAt);
      store.debugReset();

      await store.markRunning(build: '100325+100325');
      expect(store.lastFatal!['type'], 'ArgumentError');
      expect(store.uncleanExitAtMs, killedAt.millisecondsSinceEpoch);
    });
  });

  group('frames', () {
    test('keeps only our own files, newest first, bounded', () {
      final lines = [
        for (var i = 0; i < 20; i++)
          '#$i  f (package:tabs_lab/src/a$i.dart:${i + 1}:3)',
      ].join('\n');
      final frames = CrashBreadcrumbStore.ownFrames(
          StackTrace.fromString(lines));
      expect(frames.length, CrashBreadcrumbStore.maxFrames);
      expect(frames.first, 'src/a0.dart:1');
    });

    test('a stack with nothing of ours yields no frames', () {
      final frames = CrashBreadcrumbStore.ownFrames(StackTrace.fromString(
          '#0  x (dart:async/zone.dart:1399:13)\n'
          '#1  y (package:flutter/src/widgets/framework.dart:5:1)\n'));
      expect(frames, isEmpty);
    });
  });
}
