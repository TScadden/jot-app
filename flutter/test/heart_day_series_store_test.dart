import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';

/// Heart Instant Load (Dec 6, 2026) — the day-series store:
/// persistence, watermark rules, owner enforcement, the zero
/// rule, and pruning. In-memory FS injected through debugSetIO.

class _MemFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;

  HeartDaySeriesStore newStore() {
    final s = HeartDaySeriesStore.testInstance();
    s.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );
    return s;
  }
}

HrSample _s(int t, int bpm) => HrSample(timeMs: t, bpm: bpm);

/// Drains the store's serialized write chain plus the
/// microtask-scheduled deletes/index writes, so disk-state
/// assertions observe the settled FS.
Future<void> _flush(HeartDaySeriesStore s) async {
  await s.pendingWrites;
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  group('HeartDaySeriesStore', () {
    test('writeDay → readDay round-trips losslessly across instances',
        () async {
      final fs = _MemFs();
      final a = fs.newStore();
      final samples = [_s(3000, 62), _s(1000, 58), _s(2000, 71)];
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: samples,
        coveredThroughMs: 9999,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      await _flush(a);
      // A fresh instance over the same FS: disk is the source.
      final b = fs.newStore();
      await b.warmFromDisk(currentEmail: 'a@b.c');
      final day = await b.readDay('2026-12-01');
      expect(day, isNotNull);
      expect(day!.samples.map((s) => (s.timeMs, s.bpm)).toList(),
          [(1000, 58), (2000, 71), (3000, 62)]);
      expect(day.coveredThroughMs, 9999);
      expect(day.complete, isTrue);
    });

    test('zero rule: failed-read zeros are never persisted', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 0), _s(2000, 64), _s(3000, 0)],
        coveredThroughMs: 4000,
        complete: false,
      );
      await _flush(a);
      final day = await a.readDay('2026-12-01');
      expect(day!.samples.map((s) => s.bpm).toList(), [64]);
      expect(fs.dayFiles['2026-12-01'], isNot(contains('"bpm":0')));
    });

    test('mergeDay: per-timestamp merge, incoming wins', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58), _s(2000, 71)],
        coveredThroughMs: 2500,
        complete: false,
      );
      await a.mergeDay(
        dateStr: '2026-12-01',
        samples: [_s(2000, 73), _s(3000, 66)],
      );
      final day = await a.readDay('2026-12-01');
      expect(day!.samples.map((s) => (s.timeMs, s.bpm)).toList(),
          [(1000, 58), (2000, 73), (3000, 66)]);
    });

    test('mergeDay: watermark advances only on a vouched bound, '
        'never regresses, complete is sticky', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58)],
        coveredThroughMs: 2500,
        complete: false,
      );
      // Null bound: samples merge, watermark stands.
      await a.mergeDay(dateStr: '2026-12-01', samples: [_s(2000, 60)]);
      expect((await a.readDay('2026-12-01'))!.coveredThroughMs, 2500);
      // Higher bound advances.
      await a.mergeDay(
          dateStr: '2026-12-01', samples: const [], coveredThroughMs: 5000);
      expect((await a.readDay('2026-12-01'))!.coveredThroughMs, 5000);
      // Lower bound does not regress.
      await a.mergeDay(
          dateStr: '2026-12-01', samples: const [], coveredThroughMs: 3000);
      expect((await a.readDay('2026-12-01'))!.coveredThroughMs, 5000);
      // Complete sticks once set.
      await a.mergeDay(
          dateStr: '2026-12-01', samples: const [], complete: true);
      expect((await a.readDay('2026-12-01'))!.complete, isTrue);
      await a.mergeDay(dateStr: '2026-12-01', samples: const []);
      expect((await a.readDay('2026-12-01'))!.complete, isTrue);
    });

    test('legacy watermark cannot certify a delta; only a clean prefix can resume', () async {
      final fs = _MemFs();
      final store = fs.newStore();
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
      final date = _ds(now);
      int hour(int h) => start + Duration(hours: h).inMilliseconds;
      const owner = 'a@b.c';
      await store.writeDay(dateStr: date, samples: [_s(hour(1), 70)],
          coveredThroughMs: hour(6), complete: false, ownerEmail: owner);
      await store.mergeDay(dateStr: date, samples: [_s(hour(7), 140)],
          coveredThroughMs: hour(8), verifiedReadFromMs: hour(6), ownerEmail: owner);
      expect(store.peekDay(date)?.hasVerifiedPrefix, isFalse);

      await store.mergeDay(dateStr: date, samples: [_s(hour(1), 71)],
          verifiedReadFromMs: start, coveredThroughMs: hour(6), ownerEmail: owner);
      expect(store.peekDay(date)?.verifiedThroughMs, hour(6));
      // A gap cannot move the proof or overwrite an examined sample.
      await store.mergeDay(dateStr: date, samples: [_s(hour(1), 999), _s(hour(9), 150)],
          verifiedReadFromMs: hour(8), coveredThroughMs: hour(10), ownerEmail: owner);
      expect(store.peekDay(date)?.verifiedThroughMs, hour(6));
      expect(store.peekDay(date)?.samples.first.bpm, 71);

      await store.mergeDay(dateStr: date, samples: [_s(hour(7), 72)],
          verifiedReadFromMs: hour(6), coveredThroughMs: hour(8), ownerEmail: owner);
      expect(store.peekDay(date)?.verifiedThroughMs, hour(8));
      await _flush(store);
      final reload = fs.newStore();
      await reload.warmFromDisk(currentEmail: owner);
      expect((await reload.readDay(date))?.verifiedThroughMs, hour(8));
      await reload.clearIfOwnerMismatch('other@x.y');
      await reload.mergeDay(dateStr: date, samples: [_s(hour(1), 88)],
          verifiedReadFromMs: start, coveredThroughMs: hour(6), ownerEmail: owner);
      expect(reload.peekDay(date), isNull);
    });

    test('unowned persisted evidence remains chart-only', () async {
      final fs = _MemFs();
      final now = DateTime.now();
      final date = _ds(now);
      final start = DateTime(now.year, now.month, now.day)
          .millisecondsSinceEpoch;
      final through = start + const Duration(hours: 6).inMilliseconds;
      fs.dayFiles[date] = jsonEncode({
        'ownerEmail': null,
        'date': date,
        'coveredThroughMs': through,
        'complete': false,
        'verifiedFromMs': start,
        'verifiedThroughMs': through,
        't': [start + 1000],
        'b': [70],
      });
      final store = fs.newStore();
      await store.warmFromDisk(currentEmail: 'a@b.c');
      final chart = await store.readDay(date);
      expect(chart?.samples.single.bpm, 70);
      expect(chart?.hasVerifiedPrefix, isFalse);
      expect(await store.readSavedDayForSync(date, null), isNull);
    });

    test('verified overlap preserves the exact multiset, including simultaneous samples', () async {
      final fs = _MemFs();
      final store = fs.newStore();
      const owner = 'a@b.c';
      await store.warmFromDisk(currentEmail: owner);
      final now = DateTime.now();
      final date = _ds(now);
      final start = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
      int minute(int m) => start + Duration(minutes: m).inMilliseconds;
      await store.writeDay(dateStr: date, samples: [
        _s(minute(1), 115), _s(minute(1), 72),
        _s(minute(59), 140), _s(minute(59), 145),
      ], coveredThroughMs: minute(60), complete: false,
          ownerEmail: owner, verifiedFromMs: start);
      await store.mergeDay(dateStr: date, samples: [
        _s(minute(59), 120), _s(minute(59), 125),
        _s(minute(61), 72), _s(minute(61), 130),
        _s(minute(90), 100),
      ], verifiedReadFromMs: minute(45), coveredThroughMs: minute(75),
          ownerEmail: owner);
      // A later unverified chart refresh cannot collapse or rewrite
      // the samples already examined in the prefix.
      await store.mergeDay(dateStr: date, samples: [
        _s(minute(1), 999), _s(minute(90), 80),
      ], coveredThroughMs: minute(95), ownerEmail: owner);
      await _flush(store);
      final fresh = fs.newStore();
      await fresh.warmFromDisk(currentEmail: owner);
      final result = await fresh.readDay(date);
      expect(result?.verifiedThroughMs, minute(75));
      final bpm = result!.samples.where((s) => s.timeMs < minute(75))
          .map((s) => s.bpm);
      expect(bpm, unorderedEquals([115, 72, 120, 125, 72, 130]));
      expect(result.samples.where((s) => s.timeMs == minute(90)).single.bpm, 80);
    });

    test('concurrent clean merges consult the latest resident prefix', () async {
      final fs = _MemFs();
      final store = fs.newStore();
      const owner = 'a@b.c';
      await store.warmFromDisk(currentEmail: owner);
      final now = DateTime.now();
      final date = _ds(now);
      final start = DateTime(now.year, now.month, now.day)
          .millisecondsSinceEpoch;
      final six = start + const Duration(hours: 6).inMilliseconds;
      final eight = start + const Duration(hours: 8).inMilliseconds;
      final first = store.mergeDay(dateStr: date,
          samples: [_s(start + 1000, 70)], verifiedReadFromMs: start,
          coveredThroughMs: six, ownerEmail: owner);
      final second = store.mergeDay(dateStr: date,
          samples: [_s(six + 1000, 80)], verifiedReadFromMs: six,
          coveredThroughMs: eight, ownerEmail: owner);
      await Future.wait([first, second]);
      expect(store.peekDay(date)?.verifiedThroughMs, eight);
      expect(store.peekDay(date)?.samples.map((s) => s.bpm), [70, 80]);
      await _flush(store);
    });

    test('owner mismatch at warm wipes every series', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.warmFromDisk(currentEmail: 'a@b.c');
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      await _flush(a);
      expect(fs.dayFiles.keys, contains('2026-12-01'));
      final b = fs.newStore();
      await b.warmFromDisk(currentEmail: 'other@x.y');
      await _flush(b);
      expect(await b.readDay('2026-12-01'), isNull);
      expect(fs.dayFiles, isEmpty);
    });

    test('file-owner guard: a foreign day file is deleted on sight '
        'even with the index lost', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
        ownerEmail: 'a@b.c',
      );
      await _flush(a);
      fs.indexJson = null; // index lost; the file's own stamp governs
      final b = fs.newStore();
      await b.warmFromDisk(currentEmail: 'other@x.y');
      expect(await b.readDay('2026-12-01'), isNull);
      await _flush(b);
      expect(fs.dayFiles, isEmpty);
    });

    test('prune: days past the retention window go; today and '
        'yesterday never do', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      final today = DateTime.now();
      final old = today.subtract(const Duration(days: 200));
      final edge = today.subtract(
          const Duration(days: HeartDaySeriesStore.retentionDays - 1));
      final yesterday = today.subtract(const Duration(days: 1));
      await a.writeDay(
        dateStr: _ds(old),
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
      );
      await a.writeDay(
        dateStr: _ds(edge),
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
      );
      await a.writeDay(
        dateStr: _ds(yesterday),
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
      );
      await a.writeDay(
        dateStr: _ds(today),
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: false,
      );
      await _flush(a);
      expect(fs.dayFiles.containsKey(_ds(old)), isFalse);
      expect(fs.dayFiles.containsKey(_ds(edge)), isTrue);
      expect(fs.dayFiles.containsKey(_ds(yesterday)), isTrue);
      expect(fs.dayFiles.containsKey(_ds(today)), isTrue);
    });

    test('a rewrite that changes nothing never touches the disk', () async {
      // Today is re-read and re-written by every capture pass, and on
      // a device whose day holds tens of thousands of samples most of
      // those passes write byte-identical JSON (Dec 23, 2026 — the
      // founder's app was janking app-wide while this ran).
      final fs = _MemFs();
      final store = fs.newStore();
      var writes = 0;
      store.debugSetIO(
        readDay: (d) async => fs.dayFiles[d],
        writeDay: (d, j) async {
          writes++;
          fs.dayFiles[d] = j;
        },
        deleteDay: (d) async => fs.dayFiles.remove(d),
        readIndex: () async => fs.indexJson,
        writeIndex: (j) async => fs.indexJson = j,
      );
      Future<void> write({int bpm = 58, int covered = 2000}) =>
          store.writeDay(
            dateStr: '2026-12-01',
            samples: [_s(1000, bpm)],
            coveredThroughMs: covered,
            complete: true,
          );
      await write();
      await _flush(store);
      expect(writes, 1);
      // Same content twice more: still one write.
      await write();
      await write();
      await _flush(store);
      expect(writes, 1);
      // A real change goes through.
      await write(bpm: 61);
      await _flush(store);
      expect(writes, 2);
      await write(covered: 3000);
      await _flush(store);
      expect(writes, 3);
    });

    test('a day written in the compact shape reads back whole', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58), _s(2000, 61), _s(3000, 0), _s(4000, 77)],
        coveredThroughMs: 4000,
        complete: true,
      );
      await _flush(a);
      // Two flat int lists, not a list of objects per reading — and
      // the zero rule has already dropped the failed read.
      expect(fs.dayFiles['2026-12-01'], contains('"t":[1000,2000,4000]'));
      expect(fs.dayFiles['2026-12-01'], contains('"b":[58,61,77]'));
      final back = await fs.newStore().readDay('2026-12-01');
      expect(back, isNotNull);
      expect(back!.coveredThroughMs, 4000);
      expect(back.complete, isTrue);
      // The zero rule still applies on read.
      expect(back.samples.map((s) => s.bpm).toList(), [58, 61, 77]);
    });

    test('a day stored in the original shape still reads', () async {
      final fs = _MemFs();
      fs.dayFiles['2026-12-01'] =
          '{"ownerEmail":null,"date":"2026-12-01","coveredThroughMs":4000,'
          '"complete":true,"samples":[{"t":1000,"bpm":58},'
          '{"t":2000,"bpm":61}]}';
      final back = await fs.newStore().readDay('2026-12-01');
      expect(back, isNotNull);
      expect(back!.samples.map((s) => s.bpm).toList(), [58, 61]);
      expect(back.coveredThroughMs, 4000);
    });

    test('peekDay is memory-only: an unwarmed store peeks null, '
        'readDay still finds the file', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      await a.writeDay(
        dateStr: '2026-12-01',
        samples: [_s(1000, 58)],
        coveredThroughMs: 2000,
        complete: true,
      );
      final b = fs.newStore();
      expect(b.peekDay('2026-12-01'), isNull);
      expect(await b.readDay('2026-12-01'), isNotNull);
      expect(b.peekDay('2026-12-01'), isNotNull);
    });

    // Crash fix (Dec 26, 2026): residency is bounded. A capture
    // pass writes every clean day it walks — up to 180 on a
    // backfill — and each day's raw series is tens of thousands
    // of samples on a real dataset. Holding them all cost the
    // process its life (an Android memory kill: no Dart error,
    // only an unclean exit). Disk stays the source of truth, so
    // an evicted day must still read back whole.
    test('residency is bounded: a long walk keeps only the last '
        'few days in memory, and every evicted day reads back '
        'from disk', () async {
      final fs = _MemFs();
      final a = fs.newStore();
      final written = <String>[];
      for (var i = 1; i <= 40; i++) {
        final dateStr = '2026-11-${i.toString().padLeft(2, '0')}';
        written.add(dateStr);
        await a.writeDay(
          dateStr: dateStr,
          samples: [_s(1000 + i, 60 + i)],
          coveredThroughMs: 9999,
          complete: true,
          ownerEmail: 'a@b.c',
        );
        await _flush(a);
      }
      final resident =
          written.where((d) => a.peekDay(d) != null).toList();
      expect(resident.length,
          lessThanOrEqualTo(HeartDaySeriesStore.residentDays),
          reason: 'every walked day stayed in memory');
      // The most recent write is one of the survivors, and the
      // first days are gone.
      expect(a.peekDay(written.last), isNotNull);
      expect(a.peekDay(written.first), isNull);
      // Eviction is not loss: each day is on disk, known to the
      // store, and reads back with its own samples.
      for (final d in written) {
        expect(a.hasDay(d), isTrue, reason: '$d left the index');
        final back = await a.readDay(d);
        expect(back, isNotNull, reason: '$d did not read back');
        expect(back!.samples.single.bpm,
            60 + written.indexOf(d) + 1,
            reason: '$d read back the wrong day');
      }
    });

    test('capture storage readiness requires a completed successful index read',
        () async {
      final fs = _MemFs();
      final store = fs.newStore();
      final indexGate = Completer<String?>();
      store.debugSetIO(
        readDay: (d) async => fs.dayFiles[d],
        writeDay: (d, j) async => fs.dayFiles[d] = j,
        deleteDay: (d) async => fs.dayFiles.remove(d),
        readIndex: () => indexGate.future,
        writeIndex: (j) async => fs.indexJson = j,
      );
      final warming = store.warmFromDisk(currentEmail: 'a@b.c');
      expect(store.captureStorageReady, isFalse);
      indexGate.complete(null);
      await warming;
      expect(store.captureStorageReady, isTrue);
      final unavailable = fs.newStore();
      unavailable.debugSetIO(
        readDay: (d) async => null,
        writeDay: (d, j) async {},
        deleteDay: (d) async {},
        readIndex: () async => throw const FileSystemException('unavailable'),
        writeIndex: (j) async {},
      );
      await unavailable.warmFromDisk(currentEmail: 'a@b.c');
      expect(unavailable.captureStorageReady, isFalse);
    });

    test('dense durable salvage survives a read touch and concurrent merge',
        () async {
      final fs = _MemFs();
      final store = fs.newStore();
      final day = DateTime.now();
      final date = _ds(day);
      final midnight = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
      const owner = 'a@b.c';
      final morning = midnight + 3600000;
      final from = midnight + 12 * 3600000;
      final through = from + 6000000;
      await store.writeDay(dateStr: date, ownerEmail: owner,
          samples: [_s(morning, 70)], coveredThroughMs: from,
          verifiedFromMs: midnight, complete: false, durable: true);
      final writing = Completer<void>();
      final release = Completer<void>();
      store.debugSetIO(
        readDay: (d) async => fs.dayFiles[d],
        writeDay: (d, j) async {
          if (!writing.isCompleted) {
            writing.complete();
            await release.future;
          }
          fs.dayFiles[d] = j;
        },
        deleteDay: (d) async => fs.dayFiles.remove(d),
        readIndex: () async => fs.indexJson,
        writeIndex: (j) async => fs.indexJson = j,
      );
      final salvage = <HrSample>[
        for (var i = 0; i < 5000; i++) _s(from + i * 1000, 80 + i % 30),
      ];
      final saving = store.mergeDay(dateStr: date, ownerEmail: owner,
          samples: salvage, coveredThroughMs: through,
          verifiedReadFromMs: from, durable: true);
      await writing.future;
      // The plain read must not invalidate the pending checkpoint.
      expect((await store.readDay(date))!.samples.length, 1);
      final concurrent = store.mergeDay(dateStr: date, ownerEmail: owner,
          samples: [_s(through + 1000, 99)]);
      release.complete();
      await saving;
      await concurrent;
      await _flush(store);
      final reload = fs.newStore();
      await reload.warmFromDisk(currentEmail: owner);
      final recovered = await reload.readDay(date);
      expect(recovered!.samples.length, 5002);
      expect(recovered.verifiedThroughMs, through);
      expect(recovered.samples.first.bpm, 70);
      expect(recovered.samples.last.bpm, 99);
      expect(recovered.samples.sublist(1, 5001).map((s) => (s.timeMs, s.bpm)),
          salvage.map((s) => (s.timeMs, s.bpm)));
    });

    test('atomic capture retries transient storage failure; permanent '
        'failure visibly rejects without advancing the saved prefix', () async {
      final fs = _MemFs();
      final store = fs.newStore();
      final day = DateTime.now();
      final date = _ds(day);
      final midnight = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
      const owner = 'a@b.c';
      final from = midnight + 3600000;
      final through = from + 3600000;
      await store.writeDay(dateStr: date, ownerEmail: owner,
          samples: [_s(midnight + 1000, 70)], coveredThroughMs: from,
          verifiedFromMs: midnight, complete: false, durable: true);
      var failWrites = 1;
      store.debugSetIO(
        readDay: (d) async => fs.dayFiles[d],
        writeDay: (d, j) async {
          if (failWrites > 0) {
            failWrites--;
            throw const FileSystemException('injected checkpoint failure');
          }
          fs.dayFiles[d] = j;
        },
        deleteDay: (d) async => fs.dayFiles.remove(d),
        readIndex: () async => fs.indexJson,
        writeIndex: (j) async => fs.indexJson = j,
      );
      await store.mergeDay(dateStr: date, ownerEmail: owner,
          samples: [_s(from + 1000, 120)], coveredThroughMs: through,
          verifiedReadFromMs: from, durable: true);
      expect((await store.readDay(date))!.samples.length, 2);
      final saved = fs.dayFiles[date];
      failWrites = 2;
      await expectLater(store.mergeDay(dateStr: date, ownerEmail: owner,
          samples: [_s(through + 1000, 150)], coveredThroughMs: through + 3600000,
          verifiedReadFromMs: through, durable: true),
          throwsA(isA<FileSystemException>()));
      expect(fs.dayFiles[date], saved);
      expect((await store.readDay(date))!.verifiedThroughMs, through);
      final reload = fs.newStore();
      await reload.warmFromDisk(currentEmail: owner);
      expect((await reload.readDay(date))!.verifiedThroughMs, through);
      expect((await reload.readDay(date))!.samples.length, 2);
    });

    test('a day whose write has not landed yet is never evicted',
        () async {
      final fs = _MemFs();
      final a = fs.newStore();
      // Hold every disk write open, so each day's persist stays
      // queued on the write chain while the next days arrive.
      final gate = Completer<void>();
      a.debugSetIO(
        readDay: (d) async => fs.dayFiles[d],
        writeDay: (d, j) async {
          await gate.future;
          fs.dayFiles[d] = j;
        },
        deleteDay: (d) async => fs.dayFiles.remove(d),
        readIndex: () async => fs.indexJson,
        writeIndex: (j) async => fs.indexJson = j,
      );
      final written = <String>[];
      for (var i = 1; i <= 12; i++) {
        final dateStr = '2026-11-${i.toString().padLeft(2, '0')}';
        written.add(dateStr);
        await a.writeDay(
          dateStr: dateStr,
          samples: [_s(1000 + i, 60 + i)],
          coveredThroughMs: 9999,
          complete: true,
          ownerEmail: 'a@b.c',
        );
      }
      for (final d in written) {
        expect(a.peekDay(d), isNotNull,
            reason: '$d was evicted before its write landed');
      }
      gate.complete();
      await _flush(a);
      for (final d in written) {
        expect(fs.dayFiles[d], isNotNull, reason: '$d never reached disk');
      }
    });
  });
}
