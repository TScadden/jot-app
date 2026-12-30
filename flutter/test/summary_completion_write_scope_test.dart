import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';

const _owner = 'a@example.invalid';
const _root = 'offline_sync_snapshot_v1';

/// The newest day of a synthetic 3-year account.
final _today = DateTime.utc(2026, 12, 15, 12);

String _day(int ago) => _today
    .subtract(Duration(days: ago))
    .toIso8601String()
    .substring(0, 10);

Map<String, dynamic> _entry(int id, int ago) => {
      'id': id,
      'categoryId': 6,
      'timestamp':
          _today.subtract(Duration(days: ago)).millisecondsSinceEpoch,
      'body': 'Synthetic log $id with a sentence of ordinary length.',
      'chips': '[]',
    };

List<dynamic> _entries() => [
      for (var ago = 0; ago < 1095; ago++)
        for (var n = 0; n < 4; n++) _entry(ago * 4 + n, ago),
    ];

List<dynamic> _habits() => [
      for (final id in ['h1', 'h2', 'h3'])
        {
          'id': id,
          'title': 'Habit $id',
          'logs': [for (var ago = 1094; ago > 0; ago--) _day(ago)],
        },
    ];

Map<String, dynamic> _pull(List<dynamic> entries) => {
      'entries': entries,
      'categories': [
        {'id': 6, 'name': 'Mood & Energy'},
      ],
      'profile': {
        'medications': '[]',
        'reminders': '[]',
        'manualBloodPressureLogs': jsonEncode([
          for (var i = 0; i < 1095; i++) {'systolic': 120, 'day': _day(i)},
        ]),
      },
    };

class _Disk {
  final values = <String, String>{};
  final writes = <(String, int)>[];

  OfflineSyncSnapshot open() => OfflineSyncSnapshot.testInstance()
    ..debugSetStore(
      read: (key) async => values[key],
      write: (key, value) async {
        writes.add((key, value.length));
        values[key] = value;
      },
      delete: (key) async {
        values.remove(key);
      },
    );
}

/// The single blob the store used to write on every save.
String _oldBlob() => jsonEncode({
      'ownerEmail': _owner,
      ..._pull(_entries()),
      'habits': _habits(),
    });

void main() {
  test('completion saves write only the changed records', () async {
    final disk = _Disk();
    final store = disk.open();
    await store.savePull(_pull(_entries()), owner: _owner);
    await store.saveHabits(_habits(), owner: _owner);
    disk.writes.clear();

    // The last check-in, the History mirror's pull, then the habits
    // list the server answers with.
    final watch = Stopwatch()..start();
    await store.applyConfirmedHabitLog(
        habitId: 'h3', date: _day(0), completed: true, owner: _owner);
    await store.savePull(
        _pull([_entry(99999, 0), ..._entries()]), owner: _owner);
    await store.saveHabits([
      for (final row in _habits())
        if ((row as Map)['id'] == 'h3')
          {...row, 'logs': [...row['logs'] as List, _day(0)]}
        else
          row,
    ], owner: _owner);
    watch.stop();

    final written = disk.writes.fold(0, (sum, w) => sum + w.$2);
    final before = Stopwatch()..start();
    final oldSize = _oldBlob().length;
    before.stop();
    printOnFailure('${disk.writes}');
    // ignore: avoid_print
    print('before: $oldSize chars per save, encode '
        '${before.elapsedMicroseconds} us; after: ${disk.writes.length} '
        'writes, $written chars, ${watch.elapsedMicroseconds} us');

    final keys = disk.writes.map((w) => w.$1).toSet();
    expect(
      keys.difference({
        _root,
        '$_root.entries.2026-12',
        '$_root.habitLogs.2026',
      }),
      isEmpty,
    );
    expect(written, lessThan(oldSize ~/ 10));
  });

  test('a reopened store reads back what was saved', () async {
    final disk = _Disk();
    final store = disk.open();
    final entries = _entries();
    await store.savePull(_pull(entries), owner: _owner);
    await store.saveHabits(_habits(), owner: _owner);

    final reopened = disk.open();
    final read = await reopened.entries(owner: _owner);
    expect(read?.map((e) => e.id), [for (final row in entries) (row as Map)['id']]);
    final habits = await reopened.habits(owner: _owner);
    expect(habits?.map((h) => h.id), ['h1', 'h2', 'h3']);
    expect(habits?.first.logs, [for (var ago = 1094; ago > 0; ago--) _day(ago)]);
    expect(
      (await reopened.profile(owner: _owner))?['manualBloodPressureLogs'],
      _pull(const [])['profile']['manualBloodPressureLogs'],
    );
  });

  test('the old single blob is split at load, not at completion', () async {
    final disk = _Disk()..values[_root] = _oldBlob();
    final store = disk.open();
    await store.warmFromDisk(currentEmail: _owner);
    await pumpEventQueue();
    expect(disk.values[_root]!.length, lessThan(4000));
    disk.writes.clear();

    await store.applyConfirmedHabitLog(
        habitId: 'h1', date: _day(0), completed: true, owner: _owner);
    await pumpEventQueue();

    expect(disk.writes.map((w) => w.$1).toSet(), {'$_root.habitLogs.2026'});
    expect(await disk.open().entries(owner: _owner), hasLength(1095 * 4));
  });

  test('logout removes every key, loaded or not', () async {
    for (final loadFirst in [true, false]) {
      final disk = _Disk();
      await disk.open().savePull(_pull(_entries()), owner: _owner);
      final store = disk.open();
      if (loadFirst) await store.entries(owner: _owner);
      await store.clear();
      await pumpEventQueue();
      expect(disk.values, isEmpty, reason: 'loadFirst: $loadFirst');
    }
  });
}
