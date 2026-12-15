import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('support_report_queue_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Map<String, Object?> samplePayload(int index) {
    return <String, Object?>{
      'v': 1,
      'operation': Operation.habitCheckin.wire,
      'attempts': index,
    };
  }

  test('queue_cap_20_evicts_oldest', () async {
    var clock = DateTime.utc(2026, 12, 13, 10, 0, 0);
    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => clock,
    );

    final refs = <String>[];
    for (var i = 0; i < 25; i++) {
      clock = clock.add(const Duration(seconds: 5));
      final item = await queue.enqueue(samplePayload(i));
      expect(item, isNotNull);
      refs.add(item!.ref.wire);
    }

    final entries = await queue.listEntries();
    expect(entries.length, equals(20));
    // Oldest 5 evicted; newest 20 retained in oldest-to-newest order.
    expect(entries.map((e) => e.ref.wire).toList(), equals(refs.sublist(5)));
    expect(entries.first.payload['attempts'], equals(5));
    expect(entries.last.payload['attempts'], equals(24));
  });

  test('queue_prunes_7_days', () async {
    var clock = DateTime.utc(2026, 12, 1, 10, 0, 0);
    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => clock,
    );

    final oldEntry = await queue.enqueue(samplePayload(1));
    expect(oldEntry, isNotNull);

    // Advance 6 days -> still within 7-day window.
    clock = clock.add(const Duration(days: 6));
    final freshEntry = await queue.enqueue(samplePayload(2));
    expect(freshEntry, isNotNull);

    // Advance 2 more days -> first entry is 8 days old, second is 2 days old.
    clock = clock.add(const Duration(days: 2));
    final reloaded = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => clock,
    );
    await reloaded.init();

    final entries = await reloaded.listEntries();
    expect(entries.length, equals(1));
    expect(entries.single.ref.wire, equals(freshEntry!.ref.wire));

    // Removal policy check: 2xx / 400 / 413 / 422 delete; 429 / 500 keep.
    expect(ReportQueue.shouldDeleteForHttpStatus(200), isTrue);
    expect(ReportQueue.shouldDeleteForHttpStatus(201), isTrue);
    expect(ReportQueue.shouldDeleteForHttpStatus(400), isTrue);
    expect(ReportQueue.shouldDeleteForHttpStatus(413), isTrue);
    expect(ReportQueue.shouldDeleteForHttpStatus(422), isTrue);
    expect(ReportQueue.shouldDeleteForHttpStatus(429), isFalse);
    expect(ReportQueue.shouldDeleteForHttpStatus(500), isFalse);

    await reloaded.removeByRef(freshEntry.ref.wire);
    expect(await reloaded.listEntries(), isEmpty);
  });

  test('queue_atomic_write', () async {
    var clock = DateTime.utc(2026, 12, 13, 10, 0, 0);
    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => clock,
    );

    // Concurrent enqueues serialized behind the single async lock.
    final results = await Future.wait(
      List.generate(5, (i) => queue.enqueue(samplePayload(i))),
    );
    expect(results.every((r) => r != null), isTrue);

    final supportDir = Directory('${tempDir.path}${Platform.pathSeparator}support_report');
    final queueFile = File('${supportDir.path}${Platform.pathSeparator}queue.json');
    expect(queueFile.existsSync(), isTrue);

    // No leftover temp files after atomic rename.
    final leftoverTmps = supportDir
        .listSync()
        .where((e) => e.path.endsWith('.tmp') || e.path.contains('.tmp.'))
        .toList();
    expect(leftoverTmps, isEmpty);

    final raw = jsonDecode(queueFile.readAsStringSync()) as List<dynamic>;
    expect(raw.length, equals(5));

    // Sign-out deletes the entire queue file.
    await queue.clearOnSignOut();
    expect(queueFile.existsSync(), isFalse);
  });

  test('queue_corrupt_recovers', () async {
    final supportDir = Directory('${tempDir.path}${Platform.pathSeparator}support_report');
    await supportDir.create(recursive: true);
    final queueFile = File('${supportDir.path}${Platform.pathSeparator}queue.json');
    await queueFile.writeAsString('{not valid json!!!');

    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => DateTime.utc(2026, 12, 13, 10, 0, 0),
    );
    await queue.init();

    expect(await queue.listEntries(), isEmpty);
    expect(queueFile.existsSync(), isTrue);
    expect(jsonDecode(queueFile.readAsStringSync()), equals([]));

    // Queue remains usable after recovery.
    final item = await queue.enqueue(samplePayload(1));
    expect(item, isNotNull);
    expect((await queue.listEntries()).length, equals(1));
  });

  test('ref_format_and_uniqueness', () async {
    final queue = ReportQueue(
      directoryProvider: () async => tempDir,
      now: () => DateTime.utc(2026, 12, 13, 10, 0, 0),
    );

    final crockfordPattern = RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$');
    final formattedPattern = RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$');
    final seen = <String>{};

    for (var i = 0; i < 40; i++) {
      final item = await queue.enqueue(samplePayload(i));
      expect(item, isNotNull);
      final wire = item!.ref.wire;
      final formatted = item.ref.formatted;

      expect(crockfordPattern.hasMatch(wire), isTrue, reason: 'Invalid Crockford ref: $wire');
      expect(formattedPattern.hasMatch(formatted), isTrue, reason: 'Invalid formatted ref: $formatted');
      expect(wire.contains(RegExp(r'[ILOU]')), isFalse);
      expect(seen.add(wire), isTrue, reason: 'Duplicate ref generated: $wire');
    }
  });
}
